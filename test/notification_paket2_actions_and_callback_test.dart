import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/services/notification_service.dart';
import 'package:mekaar_chat/data/services/push_notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Paket 2 NU-04 — Native Tandai Dibaca (consumeAndSyncNativeMarkReadRooms)', () {
    test('menyinkronkan seluruh roomId valid dan melewati string kosong', () async {
      final syncedRooms = <String>[];

      final count = await NotificationService.consumeAndSyncNativeMarkReadRooms(
        fetchRoomIds: () async => ['room-1', '  ', '', 'room-2'],
        markReadExecutor: (roomId) async {
          syncedRooms.add(roomId);
        },
      );

      expect(count, 2);
      expect(syncedRooms, ['room-1', 'room-2']);
    });

    test('mengembalikan 0 jika tidak ada antrean room tertunda', () async {
      var called = false;

      final count = await NotificationService.consumeAndSyncNativeMarkReadRooms(
        fetchRoomIds: () async => const <String>[],
        markReadExecutor: (_) async {
          called = true;
        },
      );

      expect(count, 0);
      expect(called, isFalse);
    });

    test('tetap melanjutkan room lain apabila satu sinkronisasi gagal', () async {
      final syncedRooms = <String>[];

      final count = await NotificationService.consumeAndSyncNativeMarkReadRooms(
        fetchRoomIds: () async => ['room-fail', 'room-ok'],
        markReadExecutor: (roomId) async {
          if (roomId == 'room-fail') {
            throw Exception('network error');
          }
          syncedRooms.add(roomId);
        },
      );

      expect(count, 1);
      expect(syncedRooms, ['room-ok']);
    });
  });

  group('Paket 2 NU-06 — Panggil Balik Langsung (isOutgoingCallback)', () {
    test('NotificationRoute mempertahankan isOutgoingCallback pada encode/decode JSON', () {
      const callbackRoute = NotificationRoute(
        type: NotificationRouteType.call,
        roomId: 'room-cb',
        callerId: 'user-other',
        callerName: 'Mika',
        callType: 'video',
        isOutgoingCallback: true,
      );

      final decoded = NotificationRoute.fromPayload(callbackRoute.encodePayload());
      expect(decoded, isNotNull);
      expect(decoded!.type, NotificationRouteType.call);
      expect(decoded.roomId, 'room-cb');
      expect(decoded.callerId, 'user-other');
      expect(decoded.callerName, 'Mika');
      expect(decoded.callType, 'video');
      expect(decoded.isOutgoingCallback, isTrue);

      const standardRoute = NotificationRoute(
        type: NotificationRouteType.call,
        callId: 'call-1',
        roomId: 'room-1',
        callerId: 'user-1',
      );
      final decodedStandard =
          NotificationRoute.fromPayload(standardRoute.encodePayload());
      expect(decodedStandard?.isOutgoingCallback, isFalse);
    });

    test('PushNotificationService memvalidasi rute callback tanpa callId dan mengkonversi action callback', () {
      const validCallback = NotificationRoute(
        type: NotificationRouteType.call,
        roomId: 'room-cb',
        callerId: 'user-2',
        callType: 'voice',
        isOutgoingCallback: true,
      );
      const invalidIncomingWithoutCallId = NotificationRoute(
        type: NotificationRouteType.call,
        roomId: 'room-cb',
        callerId: 'user-2',
        isOutgoingCallback: false,
      );

      expect(PushNotificationService.isValidRouteTarget(validCallback), isTrue);
      expect(
        PushNotificationService.isValidRouteTarget(invalidIncomingWithoutCallId),
        isFalse,
      );

      NotificationRoute? captured;
      PushNotificationService.handleCallIntentPayloadForTest(
        {
          'action': 'callback',
          'roomId': 'room-99',
          'callerId': 'user-99',
          'callerName': 'Sari',
          'callType': 'video',
        },
        (route) => captured = route,
      );

      expect(captured, isNotNull);
      expect(captured!.type, NotificationRouteType.call);
      expect(captured!.isOutgoingCallback, isTrue);
      expect(captured!.roomId, 'room-99');
      expect(captured!.callerId, 'user-99');
      expect(captured!.callerName, 'Sari');
      expect(captured!.callType, 'video');
    });
  });
}
