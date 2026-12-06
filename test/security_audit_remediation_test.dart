import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/data/repositories/chat_repository.dart';
import 'package:mekaar_chat/data/services/local_message_database.dart';
import 'package:mekaar_chat/data/services/supabase_service.dart';
import 'package:mekaar_chat/features/chat/providers/chat_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Paket A (P1-2) — Gating Bukti Baca & Penanda Lokal', () {
    test('shouldPublishReadReceipt mencerminkan status readReceiptsProvider', () {
      expect(shouldPublishReadReceipt(true), isTrue);
      expect(shouldPublishReadReceipt(false), isFalse);
    });

    test('resolveEffectiveLastReadAt memilih waktu terbaru antara server dan lokal (UTC ISO-8601)', () {
      final tServer = DateTime.parse('2026-12-07T04:00:00Z');
      final tLocalNewer = DateTime.parse('2026-12-07T05:30:00Z');
      final tLocalOlder = DateTime.parse('2026-12-07T03:00:00Z');

      expect(
        ChatRepository.resolveEffectiveLastReadAt(),
        isNull,
      );
      expect(
        ChatRepository.resolveEffectiveLastReadAt(serverLastReadAt: tServer),
        tServer,
      );
      expect(
        ChatRepository.resolveEffectiveLastReadAt(localLastReadAt: tLocalNewer),
        tLocalNewer,
      );
      expect(
        ChatRepository.resolveEffectiveLastReadAt(
          serverLastReadAt: tServer,
          localLastReadAt: tLocalNewer,
        ),
        tLocalNewer,
      );
      expect(
        ChatRepository.resolveEffectiveLastReadAt(
          serverLastReadAt: tServer,
          localLastReadAt: tLocalOlder,
        ),
        tServer,
      );
    });

    test('LocalMessageDatabase.saveRoomLocalLastReadAt bersikap monotonik', () async {
      const roomId = 'room-read-marker-test';
      final older = DateTime.parse('2026-12-07T01:00:00Z');
      final newer = DateTime.parse('2026-12-07T02:00:00Z');

      await LocalMessageDatabase.instance.saveRoomLocalLastReadAt(roomId, newer);
      expect(
        await LocalMessageDatabase.instance.getRoomLocalLastReadAt(roomId),
        newer,
      );

      // Stempel lebih lama tidak boleh memundurkan penanda baca lokal
      await LocalMessageDatabase.instance.saveRoomLocalLastReadAt(roomId, older);
      expect(
        await LocalMessageDatabase.instance.getRoomLocalLastReadAt(roomId),
        newer,
      );
    });
  });

  group('Paket B (P2-2) — Deteksi Error Legal Hold & Outcome', () {
    test('isLegalHoldBlockedError mengenali exception berawalan LEGAL_HOLD_BLOCKED', () {
      expect(
        ChatRepository.isLegalHoldBlockedError(
          Exception(
            'LEGAL_HOLD_BLOCKED: Penghapusan diblokir karena ada peserta dalam penahanan hukum.',
          ),
        ),
        isTrue,
      );
      expect(
        ChatRepository.isLegalHoldBlockedError('legal_hold_blocked: hold aktif'),
        isTrue,
      );
      expect(
        ChatRepository.isLegalHoldBlockedError(Exception('SocketException: timeout')),
        isFalse,
      );
    });

    test('RoomDeletionOutcome membedakan selesai, ditahan legal hold, dan gagal jaringan', () {
      expect(
        RoomDeletionOutcome.values,
        containsAll([
          RoomDeletionOutcome.completed,
          RoomDeletionOutcome.heldByLegalHold,
          RoomDeletionOutcome.failed,
        ]),
      );
    });

    test('Burn & scheduled wipe tidak menghapus pool lokal bila server melempar LEGAL_HOLD_BLOCKED', () async {
      final repo = ChatRepository(SupabaseService());
      const roomId = 'room-legal-hold-guard';
      final ts = DateTime.parse('2026-12-07T04:00:00Z');
      final pool = <String, Message>{
        'msg-1': Message(
          id: 'msg-1',
          roomId: roomId,
          senderId: 'user-a',
          content: 'Bukti pesan penting',
          type: MessageType.text,
          createdAt: ts,
          updatedAt: ts,
        ),
      };
      repo.activeRoomMessagePools[roomId] = pool;

      final burnOutcome = await repo.executeRoomBurnOnExit(
        roomId,
        rpcOverride: (_) async {
          throw Exception(
            'LEGAL_HOLD_BLOCKED: Penghapusan diblokir karena ada peserta dalam penahanan hukum.',
          );
        },
      );
      expect(burnOutcome, RoomDeletionOutcome.heldByLegalHold);
      expect(pool.containsKey('msg-1'), isTrue);

      final wipeRes = await repo.executeRoomScheduledWipe(
        roomId,
        rpcOverride: (_) async {
          throw Exception(
            'LEGAL_HOLD_BLOCKED: Pembersihan diblokir karena ada peserta dalam penahanan hukum.',
          );
        },
      );
      expect(wipeRes.outcome, RoomDeletionOutcome.heldByLegalHold);
      expect(wipeRes.deletedCount, 0);
      expect(pool.containsKey('msg-1'), isTrue);
    });
  });
}
