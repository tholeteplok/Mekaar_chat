import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/repositories/chat_repository.dart';
import 'package:mekaar_chat/features/chat/controllers/chat_screen_controller.dart';
import 'package:mekaar_chat/features/chat/providers/chat_provider.dart';

class _FakePurgeChatRepository extends Fake implements ChatRepository {
  final List<String?> purgeTargets = <String?>[];

  @override
  Future<int> purgeExpiredMessages({String? targetRoomId}) async {
    purgeTargets.add(targetRoomId);
    return 1;
  }
}

void main() {
  group('Temuan #24 — Timer Purge Saat Mengetik (P24-1) & Fail-Loud RPC (P24-4)', () {
    testWidgets(
      'P24-1: tick purge 10 detik tetap mengeksekusi purgeExpiredMessages meski composerFocusNode fokus dan keyboard terbuka',
      (tester) async {
        final fakeRepo = _FakePurgeChatRepository();
        final focusNode = FocusNode();
        final lastSeenNotifier = ValueNotifier<DateTime?>(null);
        ChatScreenController? controller;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              chatRepositoryProvider.overrideWithValue(fakeRepo),
            ],
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  controller ??= ChatScreenController(
                    chatId: 'room_24',
                    ref: ref,
                    composerFocusNode: focusNode,
                    isKeyboardVisible: () => true,
                    isMounted: () => true,
                    hasExpiringMessages: () => true,
                    otherLastSeenNotifier: lastSeenNotifier,
                  );
                  return Scaffold(
                    body: TextField(focusNode: focusNode),
                  );
                },
              ),
            ),
          ),
        );

        focusNode.requestFocus();
        await tester.pump();
        expect(focusNode.hasFocus, isTrue);

        controller!.syncPurgeTimerState();
        await tester.pump(const Duration(seconds: 10));

        expect(fakeRepo.purgeTargets, equals(<String?>['room_24']));
        expect(focusNode.hasFocus, isTrue);

        controller!.dispose();
        focusNode.dispose();
        lastSeenNotifier.dispose();
      },
    );

    test(
      'P24-4: runDisappearingDurationWithRetry sukses di percobaan 1, pulih di retry ke-2, dan fail-loud saat keduanya gagal',
      () async {
        // 1. Sukses langsung pada percobaan pertama
        var calls = 0;
        await ChatRepository.runDisappearingDurationWithRetry(() async {
          calls++;
        }, retryDelay: Duration.zero);
        expect(calls, equals(1));

        // 2. Gagal sekali (transien), sukses pada retry
        var transientCalls = 0;
        await ChatRepository.runDisappearingDurationWithRetry(() async {
          transientCalls++;
          if (transientCalls == 1) {
            throw Exception('transient network error');
          }
        }, retryDelay: Duration.zero);
        expect(transientCalls, equals(2));

        // 3. Gagal deterministik di kedua percobaan -> harus melempar exception (fail-loud)
        var failingCalls = 0;
        await expectLater(
          () => ChatRepository.runDisappearingDurationWithRetry(() async {
            failingCalls++;
            throw StateError('column disappearing_minutes does not exist');
          }, retryDelay: Duration.zero),
          throwsStateError,
        );
        expect(failingCalls, equals(2));
      },
    );
  });
}
