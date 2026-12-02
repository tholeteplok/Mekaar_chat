import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/services/notification_service.dart';
import 'package:mekaar_chat/data/services/push_notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Wave 1 — N-04: SOS Native Intent Routing', () {
    test('handleSosIntentPayload meneruskan field server (sessionId/userId/victimName) ke NotificationRoute.sos', () {
      NotificationRoute? capturedRoute;

      PushNotificationService.handleSosIntentPayload(
        {
          'action': 'view_sos',
          'sessionId': 'sos-sess-123',
          'userId': 'victim-456',
          'victimName': 'Sari Pertiwi',
        },
        (route) => capturedRoute = route,
      );

      expect(capturedRoute, isNotNull);
      expect(capturedRoute!.type, NotificationRouteType.sos);
      expect(capturedRoute!.sessionId, 'sos-sess-123');
      expect(capturedRoute!.userId, 'victim-456');
      expect(capturedRoute!.userName, 'Sari Pertiwi');
    });

    test('handleSosIntentPayload mendukung fallback field legacy (alertId/senderName) dan mengabaikan sessionId kosong', () {
      NotificationRoute? capturedRoute;

      PushNotificationService.handleSosIntentPayload(
        {
          'alertId': 'sos-legacy-789',
          'user_id': 'u-999',
          'senderName': 'Rina',
        },
        (route) => capturedRoute = route,
      );

      expect(capturedRoute, isNotNull);
      expect(capturedRoute!.sessionId, 'sos-legacy-789');
      expect(capturedRoute!.userId, 'u-999');
      expect(capturedRoute!.userName, 'Rina');

      NotificationRoute? ignoredRoute;
      PushNotificationService.handleSosIntentPayload(
        {'action': 'view_sos', 'sessionId': ''},
        (route) => ignoredRoute = route,
      );
      expect(ignoredRoute, isNull);
    });
  });

  group('Wave 1 — N-07: Isolasi cancelAllMessageNotifications', () {
    setUp(() {
      NotificationService.debugResetTrackedIds();
      NotificationService.debugCancelHook = null;
    });

    tearDown(() {
      NotificationService.debugResetTrackedIds();
      NotificationService.debugCancelHook = null;
    });

    test('Hanya membatalkan ID pesan terlacak, tidak menghapus SOS (999), masking (888), call (7001), atau trip', () async {
      final cancelledIds = <int>[];
      NotificationService.debugCancelHook = (id) async {
        cancelledIds.add(id);
      };

      final roomMsgId1 = NotificationService.getMessageNotificationId('room-a');
      final roomMsgId2 = NotificationService.getMessageNotificationId('room-b');
      const tripId = 0x54524950 ^ 42;

      NotificationService.debugTrackMessageNotificationId(roomMsgId1);
      NotificationService.debugTrackMessageNotificationId(roomMsgId2);
      // Simulasikan ID dilindungi agar tetap tidak dibatalkan walau masuk tracking
      NotificationService.debugTrackMessageNotificationId(
        NotificationService.sosNotificationId,
      );
      NotificationService.debugTrackMessageNotificationId(
        NotificationService.maskedVictimNotificationId,
      );
      NotificationService.debugTrackMessageNotificationId(
        NotificationService.incomingCallNotificationId,
      );
      NotificationService.debugTrackTripNotificationId(tripId);
      NotificationService.debugTrackMessageNotificationId(tripId);

      await NotificationService.cancelAllMessageNotifications();

      expect(cancelledIds, containsAll([roomMsgId1, roomMsgId2]));
      expect(cancelledIds, isNot(contains(NotificationService.sosNotificationId)));
      expect(
        cancelledIds,
        isNot(contains(NotificationService.maskedVictimNotificationId)),
      );
      expect(
        cancelledIds,
        isNot(contains(NotificationService.incomingCallNotificationId)),
      );
      expect(cancelledIds, isNot(contains(tripId)));
      expect(NotificationService.debugActiveMessageNotificationIds, isEmpty);
    });
  });

  group('Wave 1 — N-06: Background Notification Action Handler & Offline Queue', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      NotificationService.debugCancelHook = (_) async {};
    });

    tearDown(() {
      NotificationService.debugCancelHook = null;
    });

    test('Memproses aksi trip Sudah Sampai, Tunda 15 Menit, dan Tolak Panggilan saat app mati', () async {
      String? confirmedTripId;
      String? snoozedTripId;
      int? snoozeMins;
      String? declinedCallId;

      await NotificationService.handleBackgroundNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          id: 1001,
          actionId: 'trip_confirm_arrived',
          payload: 'trip:trip-arrived-1',
        ),
        tripExecutor: (tripId, {required arrived, snoozeMinutes}) async {
          if (arrived) confirmedTripId = tripId;
        },
      );
      expect(confirmedTripId, 'trip-arrived-1');

      await NotificationService.handleBackgroundNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          id: 1002,
          actionId: 'trip_snooze_15',
          payload: 'trip:trip-snooze-2',
        ),
        tripExecutor: (tripId, {required arrived, snoozeMinutes}) async {
          if (!arrived) {
            snoozedTripId = tripId;
            snoozeMins = snoozeMinutes;
          }
        },
      );
      expect(snoozedTripId, 'trip-snooze-2');
      expect(snoozeMins, 15);

      final callPayload = const NotificationRoute(
        type: NotificationRouteType.call,
        callId: 'call-decline-99',
        roomId: 'room-1',
      ).encodePayload();

      await NotificationService.handleBackgroundNotificationResponse(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          id: NotificationService.incomingCallNotificationId,
          actionId: NotificationService.actionCallDecline,
          payload: callPayload,
        ),
        callDeclineExecutor: (callId) async {
          declinedCallId = callId;
        },
      );
      expect(declinedCallId, 'call-decline-99');
    });

    test('Mengantrekan aksi background yang gagal saat offline dan me-replay saat flushPendingBackgroundActions', () async {
      await NotificationService.handleBackgroundNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          id: 2001,
          actionId: 'trip_confirm_arrived',
          payload: 'trip:trip-offline-1',
        ),
        tripExecutor: (_, {required arrived, snoozeMinutes}) async {
          throw Exception('Network unavailable');
        },
      );

      final callPayload = const NotificationRoute(
        type: NotificationRouteType.call,
        callId: 'call-offline-2',
      ).encodePayload();
      await NotificationService.handleBackgroundNotificationResponse(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          id: NotificationService.incomingCallNotificationId,
          actionId: NotificationService.actionCallDecline,
          payload: callPayload,
        ),
        callDeclineExecutor: (_) async {
          throw Exception('Network unavailable');
        },
      );

      final replayedTrips = <String>[];
      final replayedCalls = <String>[];
      final flushedCount =
          await NotificationService.flushPendingBackgroundActions(
            tripExecutor: (tripId, {required arrived, snoozeMinutes}) async {
              replayedTrips.add('$tripId:$arrived');
            },
            callDeclineExecutor: (callId) async {
              replayedCalls.add(callId);
            },
          );

      expect(flushedCount, 2);
      expect(replayedTrips, ['trip-offline-1:true']);
      expect(replayedCalls, ['call-offline-2']);

      // Pastikan antrean sudah bersih setelah flush berhasil
      final secondFlush =
          await NotificationService.flushPendingBackgroundActions(
            tripExecutor: (_, {required arrived, snoozeMinutes}) async {},
            callDeclineExecutor: (_) async {},
          );
      expect(secondFlush, 0);
    });
  });
}
