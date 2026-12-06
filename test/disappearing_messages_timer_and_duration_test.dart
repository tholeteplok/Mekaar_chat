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

    test(
      'resolveEffectiveAutoDeleteAt memilih tenggat paling awal antara disappearing dan scheduled wipe',
      () {
        final nowUtc = DateTime.parse('2026-12-06T03:01:56Z'); // 10:01:56 WIB
        final tomorrow17WibUtc = DateTime.parse('2026-12-07T10:00:00Z'); // 17:00 WIB besok
        final inTwoMinutesUtc = nowUtc.add(const Duration(minutes: 2));
        final pastWipeUtc = nowUtc.subtract(const Duration(minutes: 5));

        // 1. 5 menit + scheduled wipe besok 17:00 -> +5 menit menang (tidak memanjang ke 31 jam)
        expect(
          resolveEffectiveAutoDeleteAt(
            nowUtc: nowUtc,
            autoDeleteMinutes: 5,
            autoDeleteHours: 1,
            scheduledWipeTargetAt: tomorrow17WibUtc,
          ),
          equals(nowUtc.add(const Duration(minutes: 5))),
        );

        // 2. 60 menit + scheduled wipe 2 menit lagi -> scheduled wipe menang
        expect(
          resolveEffectiveAutoDeleteAt(
            nowUtc: nowUtc,
            autoDeleteMinutes: 60,
            autoDeleteHours: 1,
            scheduledWipeTargetAt: inTwoMinutesUtc,
          ),
          equals(inTwoMinutesUtc),
        );

        // 3. Hanya 45 menit tanpa scheduled wipe -> +45 menit
        expect(
          resolveEffectiveAutoDeleteAt(
            nowUtc: nowUtc,
            autoDeleteMinutes: 45,
            autoDeleteHours: 1,
          ),
          equals(nowUtc.add(const Duration(minutes: 45))),
        );

        // 4. Hanya scheduled wipe di masa depan -> wipe target; di masa lalu -> null
        expect(
          resolveEffectiveAutoDeleteAt(
            nowUtc: nowUtc,
            scheduledWipeTargetAt: tomorrow17WibUtc,
          ),
          equals(tomorrow17WibUtc),
        );
        expect(
          resolveEffectiveAutoDeleteAt(
            nowUtc: nowUtc,
            scheduledWipeTargetAt: pastWipeUtc,
          ),
          isNull,
        );
      },
    );

    test(
      'P25-4: resolveAutoDeleteAfterWipeOff memulihkan tenggat custom menit (bukan jam / null) dan null saat nonaktif',
      () {
        final createdAtUtc = DateTime.parse('2026-12-06T10:00:00Z');

        // Custom 5 menit -> +5 menit tepat (bukan +1 jam atau null)
        expect(
          ChatRepository.resolveAutoDeleteAfterWipeOff(
            createdAtUtc: createdAtUtc,
            effectiveDisappearingMinutes: 5,
          ),
          equals(DateTime.parse('2026-12-06T10:05:00Z')),
        );

        // Custom 90 menit -> +90 menit tepat
        expect(
          ChatRepository.resolveAutoDeleteAfterWipeOff(
            createdAtUtc: createdAtUtc,
            effectiveDisappearingMinutes: 90,
          ),
          equals(DateTime.parse('2026-12-06T11:30:00Z')),
        );

        // Nonaktif (0 atau negatif) -> null
        expect(
          ChatRepository.resolveAutoDeleteAfterWipeOff(
            createdAtUtc: createdAtUtc,
            effectiveDisappearingMinutes: 0,
          ),
          isNull,
        );
        expect(
          ChatRepository.resolveAutoDeleteAfterWipeOff(
            createdAtUtc: createdAtUtc,
            effectiveDisappearingMinutes: -5,
          ),
          isNull,
        );
      },
    );
  });
}
