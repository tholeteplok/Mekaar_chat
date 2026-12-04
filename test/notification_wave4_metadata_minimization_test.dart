import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/models/contact_model.dart';
import 'package:mekaar_chat/data/services/push_notification_service.dart';
import 'package:mekaar_chat/features/chat/providers/private_vault_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Wave 4 — N-01 Opsi A Item C: Peta Nama Lokal Non-Vault', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('buildNonCloakedNotificationNameMap mengecualikan ruang & kontak terselubung', () {
      final createdAt = DateTime.utc(2026, 12, 2, 12, 0);
      final rooms = <Map<String, dynamic>>[
        {
          'id': 'room-normal',
          'name': 'Budi Santoso',
          'otherUserId': 'u-budi',
          'isGroup': false,
        },
        {
          'id': 'room-group',
          'name': 'Keluarga Inti',
          'isGroup': true,
        },
        {
          'id': 'room-vault-direct',
          'name': 'Rahasia Room',
          'otherUserId': 'u-open-other',
          'isGroup': false,
        },
        {
          'id': 'room-vault-contact',
          'name': 'Kontak Rahasia',
          'otherUserId': 'u-cloaked',
          'isGroup': false,
        },
      ];

      final contacts = <ContactItem>[
        ContactItem(
          id: 'c-1',
          contactUserId: 'u-budi',
          username: 'budi',
          displayName: 'Budi Santoso',
          createdAt: createdAt,
        ),
        ContactItem(
          id: 'c-2',
          contactUserId: 'u-cloaked',
          username: 'rahasia',
          displayName: 'Nama Rahasia Vault',
          createdAt: createdAt,
          isVaulted: true,
          vaultSlot: 1,
        ),
      ];

      final map = buildNonCloakedNotificationNameMap(
        rooms: rooms,
        contacts: contacts,
        cloakedRoomIds: {'room-vault-direct'},
        cloakedContactIds: {'u-cloaked'},
      );

      expect(map.roomNames.keys, containsAll(['room-normal', 'room-group']));
      expect(map.roomNames.containsKey('room-vault-direct'), isFalse);
      expect(map.roomNames.containsKey('room-vault-contact'), isFalse);
      expect(map.roomIsGroup['room-group'], isTrue);
      expect(map.roomIsGroup['room-normal'], isFalse);

      expect(map.senderNames['u-budi'], 'Budi Santoso');
      expect(map.senderNames.containsKey('u-cloaked'), isFalse);
    });

    test('resolveLocalMessageDisplay menyusun judul & isi dari peta lokal dan msgType', () async {
      await PushNotificationService.syncNotificationNameMap(
        roomNames: {
          'room-1': 'Budi',
          'room-grp': 'Tim Keamanan',
        },
        roomIsGroup: {
          'room-1': false,
          'room-grp': true,
        },
        senderNames: {
          'u-budi': 'Budi',
          'u-sari': 'Sari',
        },
      );

      final directImg =
          await PushNotificationService.resolveLocalMessageDisplay(
            roomId: 'room-1',
            senderId: 'u-budi',
            msgType: 'image',
            isVaultLocked: false,
          );
      expect(directImg.title, 'Budi');
      expect(directImg.body, '📷 Gambar');
      expect(directImg.isGroup, isFalse);

      final groupDoc = await PushNotificationService.resolveLocalMessageDisplay(
        roomId: 'room-grp',
        senderId: 'u-sari',
        msgType: 'file',
        isVaultLocked: false,
      );
      expect(groupDoc.title, 'Tim Keamanan');
      expect(groupDoc.body, 'Sari: 📄 Dokumen');
      expect(groupDoc.isGroup, isTrue);

      final unmapped = await PushNotificationService.resolveLocalMessageDisplay(
        roomId: 'room-unknown',
        senderId: 'u-unknown',
        msgType: 'text',
        isVaultLocked: false,
      );
      expect(unmapped.title, 'Mekaar');
      expect(unmapped.body, 'Pesan baru masuk');

      // Gerbang Vault tetap memaksa generik walau ID ada di cache
      final lockedVault =
          await PushNotificationService.resolveLocalMessageDisplay(
            roomId: 'room-1',
            senderId: 'u-budi',
            msgType: 'image',
            isVaultLocked: true,
          );
      expect(lockedVault.title, 'Mekaar');
      expect(lockedVault.body, 'Pesan baru masuk');
      expect(lockedVault.isGroup, isFalse);
    });

    test('resolveLocalCallerName mengutamakan gerbang vault lalu peta nama lokal lalu fallback Mekaar', () async {
      await PushNotificationService.syncNotificationNameMap(
        roomNames: {'room-call': 'Mika'},
        roomIsGroup: {'room-call': false},
        senderNames: {'u-mika': 'Mika'},
      );

      expect(
        await PushNotificationService.resolveLocalCallerName(
          roomId: 'room-call',
          callerId: 'u-mika',
          isVaultLocked: false,
        ),
        'Mika',
      );
      expect(
        await PushNotificationService.resolveLocalCallerName(
          roomId: 'room-call',
          callerId: 'u-mika',
          isVaultLocked: true,
        ),
        'Mekaar',
      );
      expect(
        await PushNotificationService.resolveLocalCallerName(
          roomId: 'room-unknown',
          callerId: 'u-unknown',
          isVaultLocked: false,
        ),
        'Mekaar',
      );
    });
  });
}
