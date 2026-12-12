import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mekaar_chat/core/widgets/chat_bubble.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/data/repositories/auth_repository.dart';
import 'package:mekaar_chat/data/repositories/call_repository.dart';
import 'package:mekaar_chat/data/repositories/chat_repository.dart';
import 'package:mekaar_chat/data/repositories/forwarding_protection_repository.dart';
import 'package:mekaar_chat/data/services/e2ee_key_trust_service.dart';
import 'package:mekaar_chat/data/services/supabase_service.dart';
import 'package:mekaar_chat/features/chat/providers/chat_provider.dart';
import 'package:mekaar_chat/features/chat/providers/forwarding_protection_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakePostgrestFilterBuilder<T> extends Fake
    implements PostgrestFilterBuilder<T> {
  final Future<T> _future;

  _FakePostgrestFilterBuilder(this._future);

  @override
  Future<R> then<R>(
    FutureOr<R> Function(T value) onValue, {
    Function? onError,
  }) =>
      _future.then(onValue, onError: onError);

  @override
  Future<T> catchError(
    Function onError, {
    bool Function(Object error)? test,
  }) =>
      _future.catchError(onError, test: test);

  @override
  Future<T> whenComplete(FutureOr<void> Function() action) =>
      _future.whenComplete(action);
}

class _FakeGoTrueClient extends Fake implements GoTrueClient {
  int signOutCalls = 0;

  @override
  Future<void> signOut({SignOutScope scope = SignOutScope.local}) async {
    signOutCalls++;
  }
}

class _FakeFunctionsClient extends Fake implements FunctionsClient {
  final List<String> calledFunctions = [];
  final Map<String, Future<FunctionResponse> Function(Object? body)>
      functionHandlers = {};

  @override
  Future<FunctionResponse> invoke(
    String functionName, {
    Map<String, String>? headers,
    Object? body,
    Iterable<MultipartFile>? files,
    Map<String, dynamic>? queryParameters,
    HttpMethod method = HttpMethod.post,
    String? region,
    Future<void>? abortSignal,
  }) async {
    calledFunctions.add(functionName);
    final handler = functionHandlers[functionName];
    if (handler == null) {
      return FunctionResponse(status: 200, data: {'deleted': true});
    }
    return handler(body);
  }
}

class _FakeRpcSupabaseClient extends Fake implements SupabaseClient {
  final List<String> calledRpcs = [];
  final Map<String, Future<dynamic> Function(Map<String, dynamic>?)>
      rpcHandlers = {};
  final _FakeGoTrueClient fakeAuth = _FakeGoTrueClient();
  final _FakeFunctionsClient fakeFunctions = _FakeFunctionsClient();

  @override
  GoTrueClient get auth => fakeAuth;

  @override
  FunctionsClient get functions => fakeFunctions;

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    calledRpcs.add(fn);
    final handler = rpcHandlers[fn];
    if (handler == null) {
      return _FakePostgrestFilterBuilder<T>(Future<T>.value(null as T));
    }
    return _FakePostgrestFilterBuilder<T>(
      handler(params).then((v) => v as T),
    );
  }
}

class _FakeSupabaseService extends Fake implements SupabaseService {
  final _FakeRpcSupabaseClient fakeClient;

  _FakeSupabaseService(this.fakeClient);

  @override
  String? get currentUserId => 'owner_user_1';

  @override
  SupabaseClient get client => fakeClient;
}

class _SpyForwardChatRepository extends Fake implements ChatRepository {
  bool? lastForwardedFlag;
  String? lastSentRoomId;
  String? lastSentContent;

  @override
  bool canForwardMessage(
    Message message, {
    bool forwardingProtectionActive = false,
  }) =>
      !forwardingProtectionActive;

  @override
  Future<int> getRoomDisappearingMinutes(String roomId) async => 0;

  @override
  Future<bool> isGroupRoom(String roomId) async => false;

  @override
  Future<Message> sendMessage(
    String roomId,
    String content, {
    String? mediaUrl,
    MessageType type = MessageType.text,
    bool isViewOnce = false,
    String? replyToId,
    DateTime? autoDeleteAt,
    bool isGroup = false,
    bool isForwarded = false,
  }) async {
    lastSentRoomId = roomId;
    lastSentContent = content;
    lastForwardedFlag = isForwarded;
    final now = DateTime.utc(2026, 12, 1, 14, 0);
    return Message(
      id: 'fwd_msg_1',
      roomId: roomId,
      senderId: 'owner_user_1',
      content: content,
      type: type,
      isForwarded: isForwarded,
      createdAt: now,
      updatedAt: now,
    );
  }

  @override
  Future<void> updateLastSeen() async {}
}

class _NoProtectionRepo extends Fake
    implements ForwardingProtectionRepository {
  @override
  Future<RoomForwardingProtection> getRoomState(String roomId) async {
    return const RoomForwardingProtection(
      effective: false,
      callerEnabled: false,
      protectorCount: 0,
      participantCount: 2,
      lastChange: null,
    );
  }
}

class _FakeCallRepository extends Fake implements CallRepository {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('L6-6: E2eeKeyTrustService (TOFU, Verification & Key Change)', () {
    final service = E2eeKeyTrustService.forTesting();

    test('pins first-seen fingerprint as unverified and detects verified/changed transitions', () async {
      const owner = 'user_a';
      const peer = 'user_b';
      const fp1 = 'AAAA BBBB CCCC DDDD';
      const fp2 = '1111 2222 3333 4444';

      // First seen -> TOFU unverified, no banner
      final first = await service.evaluatePeerFingerprint(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp1,
      );
      expect(first.status, PeerKeyTrustStatus.unverified);
      expect(first.shouldShowBanner, isFalse);

      // Same key before manual verification -> unverified, no banner
      final repeat = await service.evaluatePeerFingerprint(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp1,
      );
      expect(repeat.status, PeerKeyTrustStatus.unverified);
      expect(repeat.shouldShowBanner, isFalse);

      // Mark verified manually
      final verified = await service.markVerified(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp1,
      );
      expect(verified.status, PeerKeyTrustStatus.verified);
      expect(verified.verifiedAtUtc, isNotNull);

      final verifiedCheck = await service.evaluatePeerFingerprint(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp1,
      );
      expect(verifiedCheck.status, PeerKeyTrustStatus.verified);
      expect(verifiedCheck.shouldShowBanner, isFalse);

      // Key changes after being verified -> changedFromVerified + banner
      final changed = await service.evaluatePeerFingerprint(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp2,
      );
      expect(changed.status, PeerKeyTrustStatus.changedFromVerified);
      expect(changed.previousFingerprint, fp1);
      expect(changed.shouldShowBanner, isTrue);

      // Dismiss banner acknowledges banner, preserves changedFromVerified until re-verified
      await service.acknowledgeKeyChange(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp2,
      );
      final afterAck = await service.evaluatePeerFingerprint(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp2,
      );
      expect(afterAck.status, PeerKeyTrustStatus.changedFromVerified);
      expect(afterAck.shouldShowBanner, isFalse);

      // Re-verify restores verified on fp2
      final reVerified = await service.markVerified(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp2,
      );
      expect(reVerified.status, PeerKeyTrustStatus.verified);

      // Revoke sets back to unverified
      final revoked = await service.revokeVerification(
        ownerUserId: owner,
        peerUserId: peer,
        currentFingerprint: fp2,
      );
      expect(revoked.status, PeerKeyTrustStatus.unverified);
    });

    test('triggers changedFromUnverified when unverified peer key rotates and isolates accounts', () async {
      await service.evaluatePeerFingerprint(
        ownerUserId: 'owner_1',
        peerUserId: 'peer_x',
        currentFingerprint: 'AAAA 0001',
      );
      final rotated = await service.evaluatePeerFingerprint(
        ownerUserId: 'owner_1',
        peerUserId: 'peer_x',
        currentFingerprint: 'AAAA 0002',
      );
      expect(rotated.status, PeerKeyTrustStatus.changedFromUnverified);
      expect(rotated.shouldShowBanner, isTrue);

      // Different owner sees first-seen cleanly
      final otherOwner = await service.evaluatePeerFingerprint(
        ownerUserId: 'owner_2',
        peerUserId: 'peer_x',
        currentFingerprint: 'AAAA 0002',
      );
      expect(otherOwner.status, PeerKeyTrustStatus.unverified);
      expect(otherOwner.shouldShowBanner, isFalse);
    });
  });

  group('L6-5: AuthRepository.deleteAccount & Migration 125 SQL Contract', () {
    test('calls delete-account Edge Function and clears prefs on success', () async {
      final client = _FakeRpcSupabaseClient();
      Object? capturedBody;
      client.fakeFunctions.functionHandlers['delete-account'] = (body) async {
        capturedBody = body;
        return FunctionResponse(status: 200, data: {'deleted': true});
      };

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('cached_profile_owner_user_1', '{"id":"owner_user_1"}');
      await prefs.setString('e2ee_key_trust_owner_user_1_peer_1', '{}');
      await prefs.setStringList('pinned_rooms_owner_user_1_master', ['room_1']);

      final repo = AuthRepository(_FakeSupabaseService(client));
      await repo.deleteAccount(password: 'SecretPass123!');

      expect(client.fakeFunctions.calledFunctions, ['delete-account']);
      expect(capturedBody, {'password': 'SecretPass123!'});
      expect(prefs.getString('cached_profile_owner_user_1'), isNull);
      expect(prefs.getString('e2ee_key_trust_owner_user_1_peer_1'), isNull);
      expect(prefs.getStringList('pinned_rooms_owner_user_1_master'), isNull);
    });

    test('rethrows LEGAL_HOLD_BLOCKED without clearing local profile or trust cache', () async {
      final client = _FakeRpcSupabaseClient();
      client.fakeFunctions.functionHandlers['delete-account'] = (_) async {
        throw const FunctionException(
          status: 403,
          details: {
            'code': 'LEGAL_HOLD_BLOCKED',
            'error': 'Akun sedang dalam penahanan bukti hukum.',
          },
        );
      };

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('cached_profile_owner_user_1', '{"id":"owner_user_1"}');

      final repo = AuthRepository(_FakeSupabaseService(client));
      await expectLater(
        () => repo.deleteAccount(password: 'SecretPass123!'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('LEGAL_HOLD_BLOCKED'),
          ),
        ),
      );

      expect(prefs.getString('cached_profile_owner_user_1'), isNotNull);
    });

    test('Migration 125 defines is_forwarded column and legal-hold guarded delete_my_account RPC', () {
      final sql = File(
        'supabase/migrations/125_delete_my_account_and_forwarded_flag.sql',
      ).readAsStringSync();

      expect(sql, contains('is_forwarded BOOLEAN NOT NULL DEFAULT false'));
      expect(sql, contains('CREATE OR REPLACE FUNCTION public.delete_my_account()'));
      expect(sql, contains('LEGAL_HOLD_BLOCKED'));
      expect(sql, contains('DELETE FROM auth.users WHERE id = v_uid'));
      expect(sql, contains('GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated'));
    });
  });

  group('L2-1: Message isForwarded, forwardMessage & ChatBubble Label', () {
    test('Message serialization preserves isForwarded and defaults to false', () {
      final now = DateTime.utc(2026, 12, 1, 10, 0);
      final base = Message.fromJson({
        'id': 'm1',
        'room_id': 'r1',
        'sender_id': 'u1',
        'content': 'Halo',
        'msg_type': 'text',
        'created_at': now.toIso8601String(),
        'updated_at': now.toIso8601String(),
      });
      expect(base.isForwarded, isFalse);

      final fwd = Message.fromJson({
        'id': 'm2',
        'room_id': 'r1',
        'sender_id': 'u1',
        'content': 'Halo diteruskan',
        'msg_type': 'text',
        'is_forwarded': true,
        'created_at': now.toIso8601String(),
        'updated_at': now.toIso8601String(),
      });
      expect(fwd.isForwarded, isTrue);
      expect(fwd.toJson()['is_forwarded'], isTrue);
      expect(base.copyWith(isForwarded: true).isForwarded, isTrue);
    });

    test('ChatActionsNotifier.forwardMessage sets isForwarded: true', () async {
      final spyRepo = _SpyForwardChatRepository();
      final container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(spyRepo),
          forwardingProtectionRepositoryProvider.overrideWithValue(
            _NoProtectionRepo(),
          ),
          callRepositoryProvider.overrideWithValue(_FakeCallRepository()),
        ],
      );
      addTearDown(container.dispose);

      final now = DateTime.utc(2026, 12, 1, 10, 0);
      final sourceMsg = Message(
        id: 'orig_1',
        roomId: 'room_src',
        senderId: 'user_other',
        content: 'Info penting keluarga',
        type: MessageType.text,
        createdAt: now,
        updatedAt: now,
      );

      await container.read(chatActionsProvider).forwardMessage(
            sourceMsg,
            'room_dest',
          );

      expect(spyRepo.lastSentRoomId, 'room_dest');
      expect(spyRepo.lastSentContent, 'Info penting keluarga');
      expect(spyRepo.lastForwardedFlag, isTrue);
    });

    testWidgets('ChatBubble displays "Diteruskan" only when isForwarded is true and not deleted', (
      tester,
    ) async {
      final now = DateTime.utc(2026, 12, 1, 10, 0);
      Message buildMsg({required bool isForwarded, bool isDeleted = false}) =>
          Message(
            id: 'bubble_fwd',
            roomId: 'room_1',
            senderId: 'user_other',
            content: 'Pesan terusan',
            type: MessageType.text,
            isForwarded: isForwarded,
            isDeleted: isDeleted,
            createdAt: now,
            updatedAt: now,
          );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: ChatBubble(
                message: buildMsg(isForwarded: true),
                isMe: false,
                animateEntrance: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Diteruskan'), findsOneWidget);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: ChatBubble(
                message: buildMsg(isForwarded: false),
                isMe: false,
                animateEntrance: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Diteruskan'), findsNothing);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: ChatBubble(
                message: buildMsg(isForwarded: true, isDeleted: true),
                isMe: false,
                animateEntrance: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Diteruskan'), findsNothing);
    });
  });
}
