import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/models/contact_model.dart';
import 'package:mekaar_chat/data/services/push_notification_service.dart';
import 'package:mekaar_chat/features/chat/providers/private_vault_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Paket 3 NU-02 — Peta URL Avatar Lokal Non-Vault', () {
    test('buildNonCloakedAvatarUrlMap mengecualikan 100% ruang & kontak Vault serta URL tidak valid', () {
      final createdAt = DateTime.utc(2026, 12, 9, 9, 0);

      final rooms = <Map<String, dynamic>>[
        {
          'id': 'room-1on1',
          'otherUserId': 'u-budi',
          'isGroup': false,
          'avatarUrl': 'https://cdn.example.com/budi.png',
        },
        {
          'id': 'room-group',
          'isGroup': true,
          'avatarUrl': 'https://cdn.example.com/grup.jpg',
        },
        {
          'id': 'room-invalid-url',
          'otherUserId': 'u-ani',
          'isGroup': false,
          'avatarUrl': 'file:///tmp/local.png',
        },
        {
          'id': 'room-empty-url',
          'otherUserId': 'u-citra',
          'isGroup': false,
          'avatarUrl': '   ',
        },
        {
          // Ruang langsung berstatus Vault
          'id': 'room-vault-direct',
          'otherUserId': 'u-open',
          'isGroup': false,
          'avatarUrl': 'https://cdn.example.com/secret1.png',
        },
        {
          // Ruang 1:1 milik kontak berstatus Vault
          'id': 'room-vault-contact',
          'otherUserId': 'u-cloaked',
          'isGroup': false,
          'avatarUrl': 'https://cdn.example.com/secret2.png',
        },
      ];

      final contacts = <ContactItem>[
        ContactItem(
          id: 'c-1',
          contactUserId: 'u-budi',
          username: 'budi',
          avatarUrl: 'https://cdn.example.com/budi_profile.png',
          createdAt: createdAt,
        ),
        ContactItem(
          id: 'c-vault',
          contactUserId: 'u-cloaked',
          username: 'cloaked',
          avatarUrl: 'https://cdn.example.com/secret_contact.png',
          createdAt: createdAt,
          isVaulted: true,
        ),
      ];

      final map = buildNonCloakedAvatarUrlMap(
        rooms: rooms,
        contacts: contacts,
        cloakedRoomIds: {'room-vault-direct'},
        cloakedContactIds: {'u-cloaked'},
      );

      expect(map['room_room-1on1'], 'https://cdn.example.com/budi.png');
      expect(map['room_room-group'], 'https://cdn.example.com/grup.jpg');
      expect(map['sender_u-budi'], 'https://cdn.example.com/budi_profile.png');

      expect(map.containsKey('room_room-invalid-url'), isFalse);
      expect(map.containsKey('room_room-empty-url'), isFalse);
      expect(map.containsKey('room_room-vault-direct'), isFalse);
      expect(map.containsKey('room_room-vault-contact'), isFalse);
      expect(map.containsKey('sender_u-cloaked'), isFalse);
    });

    test('PushNotificationService.syncNotificationNameMap menerima avatarUrls tanpa melempar error di unit test', () async {
      await PushNotificationService.syncNotificationNameMap(
        roomNames: const {'r-1': 'Budi'},
        roomIsGroup: const {'r-1': false},
        senderNames: const {'u-1': 'Budi'},
        mutedRooms: const {},
        avatarUrls: const {'room_r-1': 'https://cdn.example.com/budi.png'},
      );
    });
  });
}
