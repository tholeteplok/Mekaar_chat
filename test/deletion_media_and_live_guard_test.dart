import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/models/location_payload.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/data/repositories/chat_repository.dart';
import 'package:mekaar_chat/data/services/supabase_service.dart';
import 'package:mekaar_chat/features/chat/providers/chat_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakePostgrestFilterBuilder<T> extends Fake
    implements PostgrestFilterBuilder<T> {
  final Future<T> _future;

  _FakePostgrestFilterBuilder(this._future);

  @override
  Future<R> then<R>(
    FutureOr<R> Function(T value) onValue, {
    Function? onError,
  }) {
    return _future.then(onValue, onError: onError);
  }

  @override
  Future<T> catchError(
    Function onError, {
    bool Function(Object error)? test,
  }) {
    return _future.catchError(onError, test: test);
  }

  @override
  Future<T> whenComplete(FutureOr<void> Function() action) {
    return _future.whenComplete(action);
  }
}

class _FakeRpcSupabaseClient extends Fake implements SupabaseClient {
  final List<String> calledRpcs = [];
  final Map<String, Map<String, dynamic>?> rpcParams = {};
  final Map<String, Future<dynamic> Function(Map<String, dynamic>?)>
      rpcHandlers = {};

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    calledRpcs.add(fn);
    rpcParams[fn] = params;
    final handler = rpcHandlers[fn];
    if (handler == null) {
      return _FakePostgrestFilterBuilder<T>(
        Future<T>.value(null as T),
      );
    }
    return _FakePostgrestFilterBuilder<T>(
      handler(params).then((value) => value as T),
    );
  }
}

class _FakeSupabaseService extends Fake implements SupabaseService {
  final _FakeRpcSupabaseClient fakeClient;

  _FakeSupabaseService(this.fakeClient);

  @override
  String? get currentUserId => 'user_sender_1';

  @override
  SupabaseClient get client => fakeClient;
}

class _NoOpChatRoomsNotifier extends ChatRoomsNotifier {
  int refreshCalls = 0;

  _NoOpChatRoomsNotifier(super.repo);

  @override
  Future<void> refreshRooms({bool forceLoading = false}) async {
    refreshCalls++;
    if (mounted) {
      state = const AsyncValue.data([]);
    }
  }
}

class _SpyChatRepository extends Fake implements ChatRepository {
  bool throwLegalHoldOnDelete = false;
  final List<String> deletedForEveryoneIds = [];
  final List<String> hiddenForMeIds = [];
  final List<String> clearedRoomIds = [];
  final List<String> deletedChatRoomIds = [];
  final List<({String messageId, String content})> updatedContents = [];

  @override
  Future<void> deleteMessageForEveryone(
    String messageId, {
    String? roomId,
  }) async {
    if (throwLegalHoldOnDelete) {
      throw Exception('LEGAL_HOLD_BLOCKED');
    }
    deletedForEveryoneIds.add(messageId);
  }

  @override
  Future<void> hideMessageForMe(String messageId, {String? roomId}) async {
    hiddenForMeIds.add(messageId);
  }

  @override
  Future<void> updateMessageContent(String messageId, String content) async {
    updatedContents.add((messageId: messageId, content: content));
  }

  @override
  Future<void> clearChatHistory(String roomId) async {
    clearedRoomIds.add(roomId);
  }

  @override
  Future<void> deleteChat(String roomId) async {
    deletedChatRoomIds.add(roomId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('T1: Immediate storage purge on deleteMessageForEveryone', () {
    test('deletes storage media immediately when RPC returns purgeable URL', () async {
      final client = _FakeRpcSupabaseClient();
      const mediaUrl =
          'https://demo.supabase.co/storage/v1/object/public/chat-media/room_1/photo.jpg';
      client.rpcHandlers['delete_message_for_everyone_with_media'] =
          (_) async => mediaUrl;

      final purgedUrls = <String>[];
      final repo = ChatRepository(
        _FakeSupabaseService(client),
        deleteMediaByUrl: (url) async => purgedUrls.add(url),
      );

      final poolCtrl = StreamController<List<Message>>.broadcast();
      final msg = Message(
        id: 'msg_media_1',
        roomId: 'room_1',
        senderId: 'user_sender_1',
        content: 'foto',
        mediaUrl: mediaUrl,
        type: MessageType.image,
        createdAt: DateTime.utc(2026, 12, 1, 10, 0),
        updatedAt: DateTime.utc(2026, 12, 1, 10, 0),
      );
      repo.activeRoomControllers['room_1'] = poolCtrl;
      repo.activeRoomMessagePools['room_1'] = {'msg_media_1': msg};

      await repo.deleteMessageForEveryone('msg_media_1', roomId: 'room_1');

      expect(client.calledRpcs, ['delete_message_for_everyone_with_media']);
      expect(purgedUrls, [mediaUrl]);
      expect(repo.activeRoomMessagePools['room_1']!.containsKey('msg_media_1'), isFalse);

      await poolCtrl.close();
      repo.clearSessionCaches();
    });

    test('skips storage deletion when RPC returns null (Guardian or still referenced by forward)', () async {
      final client = _FakeRpcSupabaseClient();
      client.rpcHandlers['delete_message_for_everyone_with_media'] =
          (_) async => null;

      final purgedUrls = <String>[];
      final repo = ChatRepository(
        _FakeSupabaseService(client),
        deleteMediaByUrl: (url) async => purgedUrls.add(url),
      );

      await repo.deleteMessageForEveryone('msg_forwarded', roomId: 'room_1');

      expect(client.calledRpcs, ['delete_message_for_everyone_with_media']);
      expect(purgedUrls, isEmpty);
    });

    test('rethrows LEGAL_HOLD_BLOCKED without fallback or local eviction or media deletion', () async {
      final client = _FakeRpcSupabaseClient();
      client.rpcHandlers['delete_message_for_everyone_with_media'] =
          (_) async => throw Exception('LEGAL_HOLD_BLOCKED: blocked');

      final purgedUrls = <String>[];
      final repo = ChatRepository(
        _FakeSupabaseService(client),
        deleteMediaByUrl: (url) async => purgedUrls.add(url),
      );

      final msg = Message(
        id: 'msg_hold',
        roomId: 'room_1',
        senderId: 'user_sender_1',
        content: 'bukti',
        type: MessageType.image,
        mediaUrl: 'https://demo.supabase.co/storage/v1/object/public/chat-media/r/a.jpg',
        createdAt: DateTime.utc(2026, 12, 1, 10, 0),
        updatedAt: DateTime.utc(2026, 12, 1, 10, 0),
      );
      repo.activeRoomMessagePools['room_1'] = {'msg_hold': msg};

      await expectLater(
        () => repo.deleteMessageForEveryone('msg_hold', roomId: 'room_1'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('LEGAL_HOLD_BLOCKED'),
          ),
        ),
      );

      expect(client.calledRpcs, ['delete_message_for_everyone_with_media']);
      expect(purgedUrls, isEmpty);
      expect(repo.activeRoomMessagePools['room_1']!.containsKey('msg_hold'), isTrue);
      repo.clearSessionCaches();
    });

    test('falls back to delete_message_for_everyone when RPC 124 is unavailable', () async {
      final client = _FakeRpcSupabaseClient();
      client.rpcHandlers['delete_message_for_everyone_with_media'] =
          (_) async => throw Exception('PGRST202: function does not exist');
      client.rpcHandlers['delete_message_for_everyone'] = (_) async => true;

      final purgedUrls = <String>[];
      final repo = ChatRepository(
        _FakeSupabaseService(client),
        deleteMediaByUrl: (url) async => purgedUrls.add(url),
      );

      await repo.deleteMessageForEveryone('msg_old_backend', roomId: 'room_1');

      expect(
        client.calledRpcs,
        ['delete_message_for_everyone_with_media', 'delete_message_for_everyone'],
      );
      expect(purgedUrls, isEmpty);
    });
  });

  group('T3: Stop active Live Location when bubble or room is deleted', () {
    late _SpyChatRepository spyRepo;
    late _NoOpChatRoomsNotifier roomsNotifier;
    late ProviderContainer container;

    LiveLocationSessionState buildSession({
      String roomId = 'room_live_1',
      String messageId = 'msg_live_1',
    }) {
      final now = DateTime.utc(2026, 12, 1, 12, 0);
      return LiveLocationSessionState(
        roomId: roomId,
        messageId: messageId,
        expiresAtUtc: now.add(const Duration(minutes: 15)),
        lastUpdatedAtUtc: now,
        latitude: -6.2088,
        longitude: 106.8456,
      );
    }

    setUp(() {
      spyRepo = _SpyChatRepository();
      roomsNotifier = _NoOpChatRoomsNotifier(spyRepo);
      container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(spyRepo),
          chatRoomsProvider.overrideWith((ref) => roomsNotifier),
        ],
      );
    });

    tearDown(() {
      container.dispose();
    });

    test('deleteMessageForEveryone stops active live session without writing ended content', () async {
      final actions = container.read(chatActionsProvider);
      actions.setActiveLiveSessionForTesting(buildSession());
      expect(container.read(activeLiveLocationProvider), isNotNull);

      await actions.deleteMessageForEveryone(
        'msg_live_1',
        roomId: 'room_live_1',
      );

      expect(spyRepo.deletedForEveryoneIds, ['msg_live_1']);
      expect(spyRepo.updatedContents, isEmpty);
      expect(actions.activeLiveSessionForTesting, isNull);
      expect(container.read(activeLiveLocationProvider), isNull);
    });

    test('deleteMessageForEveryone preserves live session if Legal Hold blocks deletion', () async {
      final actions = container.read(chatActionsProvider);
      final session = buildSession();
      actions.setActiveLiveSessionForTesting(session);
      spyRepo.throwLegalHoldOnDelete = true;

      await expectLater(
        () => actions.deleteMessageForEveryone(
          'msg_live_1',
          roomId: 'room_live_1',
        ),
        throwsException,
      );

      expect(actions.activeLiveSessionForTesting, isNotNull);
      expect(container.read(activeLiveLocationProvider)?.messageId, 'msg_live_1');
    });

    test('hideMessageForMe marks live message ended for recipient and stops active session', () async {
      final actions = container.read(chatActionsProvider);
      actions.setActiveLiveSessionForTesting(buildSession());

      await actions.hideMessageForMe('msg_live_1', roomId: 'room_live_1');

      expect(spyRepo.hiddenForMeIds, ['msg_live_1']);
      expect(actions.activeLiveSessionForTesting, isNull);
      expect(container.read(activeLiveLocationProvider), isNull);
      expect(spyRepo.updatedContents.length, 1);
      final update = spyRepo.updatedContents.single;
      expect(update.messageId, 'msg_live_1');
      final parsed = LocationPayload.tryParse(update.content);
      expect(parsed, isNotNull);
      expect(parsed!.isLive, isTrue);
      expect(parsed.isExpiredAt(DateTime.now().toUtc().add(const Duration(seconds: 1))), isTrue);
    });

    test('clearChatHistory and deleteChat stop active live session in target room', () async {
      final actions = container.read(chatActionsProvider);
      actions.setActiveLiveSessionForTesting(buildSession());

      await actions.clearChatHistory('room_live_1');
      expect(spyRepo.clearedRoomIds, ['room_live_1']);
      expect(actions.activeLiveSessionForTesting, isNull);
      expect(spyRepo.updatedContents.length, 1);

      actions.setActiveLiveSessionForTesting(buildSession(messageId: 'msg_live_2'));
      await actions.deleteChat('room_live_1');
      expect(spyRepo.deletedChatRoomIds, ['room_live_1']);
      expect(actions.activeLiveSessionForTesting, isNull);
      expect(spyRepo.updatedContents.length, 2);
    });
  });

  group('T1 & T2: Migration 124 SQL contract assertions', () {
    test('defines legal hold, guardian guard, scrub, cross-reference check, and 24h silent purge', () {
      final sql = File(
        'supabase/migrations/124_immediate_media_purge_and_deleted_message_scrub.sql',
      ).readAsStringSync();

      expect(sql, contains('CREATE OR REPLACE FUNCTION public.delete_message_for_everyone_with_media'));
      expect(sql, contains('LEGAL_HOLD_BLOCKED'));
      expect(sql, contains("room_type = 'guardian'"));
      expect(sql, contains("content = ''"));
      expect(sql, contains('media_url = NULL'));
      expect(sql, contains('m.id <> msg_uuid'));
      expect(sql, contains("'/chat-media/'"));
      expect(sql, contains('m.is_silent_deleted = true'));
      expect(sql, contains("INTERVAL '24 hours'"));
      expect(sql, contains('purge_expired_chat_media_storage(7)'));
    });
  });
}
