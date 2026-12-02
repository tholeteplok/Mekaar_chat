import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:logger/logger.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'notification_service.dart';
import 'supabase_service.dart';
import 'notification_dedup_service.dart';
import '../repositories/device_repository.dart';
import '../repositories/notification_preferences_repository.dart';
import '../repositories/private_contact_repository.dart';
import 'device_command_handler.dart';

/// Top-level background message handler dipanggil oleh Firebase Messaging OS
/// saat aplikasi di-background atau ditutup (terminated state).
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    if (message.notification == null && message.data.isEmpty) {
      return;
    }
    WidgetsFlutterBinding.ensureInitialized();
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    await Firebase.initializeApp();
    await NotificationService.initialize();

    final data = message.data;
    final type = data['type'] as String? ?? 'message';
    final title = data['title'] as String? ?? 'Pesan Baru';
    final body = data['body'] as String? ?? 'Anda menerima pesan baru';
    final roomId = data['roomId'] as String? ?? data['room_id'] as String?;

    if (defaultTargetPlatform == TargetPlatform.android && type == 'call') {
      // Panggilan masuk sudah ditangani 0ms secara native oleh MekaarFirebaseMessagingReceiver di Android.
      // Hindari duplikasi dering atau crash di Dart background isolate.
      return;
    }

    if (type == 'call') {
      final callId = data['callId'] as String? ?? data['call_id'] as String?;
      final callStatus = data['status'] as String? ?? 'calling';
      final isCallCancelled = callStatus == 'missed' ||
          callStatus == 'ended' ||
          callStatus == 'failed' ||
          callStatus == 'declined';

      if (isCallCancelled) {
        await NotificationService.cancelIncomingCallNotification();
        if (callStatus == 'missed' && callId != null && callId.isNotEmpty) {
          final dedupKey = 'missed_$callId';
          if (!await NotificationDedupService.isDuplicateAsync(dedupKey)) {
            NotificationDedupService.markNotified(dedupKey);
            String callerName = data['callerName'] as String? ?? 'Seseorang';
            final callType = data['callType'] as String? ?? 'voice';
            final callerId = data['callerId'] as String? ?? data['caller_id'] as String?;
            await NotificationService.showMissedCallNotification(
              callerName: callerName,
              callType: callType,
              roomId: roomId,
              callId: callId,
              callerId: callerId,
            );
          }
        }
        return;
      }

      // Deduplikasi panggilan masuk: cegah notifikasi ganda jika sudah diproses via Realtime / push lain
      if (callId != null && callId.isNotEmpty) {
        if (NotificationDedupService.isDuplicate('notify_call_$callId')) {
          return;
        }
        NotificationDedupService.markNotified('notify_call_$callId');
      }

      String callerName = data['callerName'] as String? ?? 'Seseorang';
      String? callerAvatarUrl = data['callerAvatarUrl'] as String?;
      final callType = data['callType'] as String? ?? 'voice';
      final callerId = data['callerId'] as String? ?? data['caller_id'] as String?;
      bool isVaultRoom = false;

      try {
        final hiddenRooms =
            await PrivateContactRepository().getHiddenRoomIds();
        final hiddenContacts =
            await PrivateContactRepository().getHiddenContactUserIds();
        if ((roomId != null && roomId.isNotEmpty && hiddenRooms.contains(roomId)) ||
            (callerId != null && callerId.isNotEmpty && hiddenContacts.contains(callerId))) {
          isVaultRoom = true;
          callerName = 'MEKAAR';
          callerAvatarUrl = null;
        }
      } catch (_) {}

      await NotificationService.showIncomingCallNotification(
        callerName: callerName,
        callType: callType,
        roomId: roomId,
        callId: data['callId'] as String? ?? data['call_id'] as String?,
        callerId: isVaultRoom ? null : (data['callerId'] as String? ?? data['caller_id'] as String?),
        callerAvatarUrl: callerAvatarUrl,
        route: NotificationRoute(
          type: NotificationRouteType.call,
          roomId: roomId,
          callId: data['callId'] as String? ?? data['call_id'] as String?,
          callerId: isVaultRoom ? null : (data['callerId'] as String? ?? data['caller_id'] as String?),
          callerName: callerName,
          callerAvatarUrl: callerAvatarUrl,
          callType: callType,
        ),
      );
    } else if (type == 'sos') {
      // Pada Android, MekaarSosNotificationManager sudah menangani push SOS secara
      // headless 0ms di background; jangan munculkan notifikasi kedua dari Dart.
      if (!kIsWeb && Platform.isAndroid) {
        return;
      }
      final sessionId =
          data['sessionId'] as String? ?? data['session_id'] as String?;
      if (sessionId != null && sessionId.isNotEmpty) {
        final dedupKey = 'sos_$sessionId';
        if (NotificationDedupService.isDuplicate(dedupKey)) {
          return;
        }
        NotificationDedupService.markNotified(dedupKey);
      }
      await NotificationService.showLocalSOSNotification(
        title: title,
        body: body,
        data: data,
        route: NotificationRoute(
          type: NotificationRouteType.sos,
          sessionId: sessionId,
          userId: data['userId'] as String? ?? data['user_id'] as String?,
          userName: data['victimName'] as String?,
        ),
      );
    } else if (type == 'device_command') {
      await DeviceCommandHandler.handle(data);
    } else {
      // 1. Jika pesan FCM sudah menyertakan blok notification (Hybrid payload),
      // sistem operasi Android OS (Google Play Services) sudah menampilkannya secara native
      // di status bar. Lewati showMessageNotification agar kartu notifikasi tidak ganda.
      if (message.notification != null) {
        return;
      }

      // 2. Dedup ID pesan: cegah notifikasi ganda jika event ini sudah diproses jalur Realtime
      final messageId = data['id'] as String? ?? data['messageId'] as String?;
      if (messageId != null && messageId.isNotEmpty) {
        final dedupKey = 'notify_msg_$messageId';
        if (NotificationDedupService.isDuplicate(dedupKey)) {
          return;
        }
        NotificationDedupService.markNotified(dedupKey);
      }

      final isGroup =
          data['isGroup'] == 'true' || data['is_group'] == 'true';
      final groupName =
          data['groupName'] as String? ?? data['group_name'] as String?;
      final senderName =
          data['senderName'] as String? ?? data['sender_name'] as String?;

      if (isGroup) {
        try {
          final prefs = await NotificationPreferencesRepository().load();
          if (!prefs.groupNotificationsEnabled) {
            return; // Notifikasi grup dimatikan secara global oleh pengguna
          }
        } catch (_) {}
      }

      String finalTitle = title;
      String finalBody = body;
      final senderId = data['senderId'] as String? ?? data['sender_id'] as String?;
      bool isVaultRoom = false;

      try {
        final hiddenRooms =
            await PrivateContactRepository().getHiddenRoomIds();
        final hiddenContacts =
            await PrivateContactRepository().getHiddenContactUserIds();
        if ((roomId != null && roomId.isNotEmpty && hiddenRooms.contains(roomId)) ||
            (senderId != null && senderId.isNotEmpty && hiddenContacts.contains(senderId))) {
          isVaultRoom = true;
          finalTitle = 'MEKAAR';
          finalBody = 'Pesan baru masuk';
        } else {
          if (isGroup) {
            finalTitle = (groupName != null && groupName.isNotEmpty)
                ? groupName
                : 'Grup MEKAAR';
            final sName = (senderName != null && senderName.isNotEmpty)
                ? senderName
                : 'Seseorang';
            finalBody = '$sName: $body';
          } else {
            // Self-Healing untuk kontak terbuka (non-vault):
            // Jika server FCM mengirimkan judul generic 'MEKAAR', pulihkan nama pengirim asli.
            if (senderName != null && senderName.isNotEmpty && senderName != 'MEKAAR') {
              finalTitle = senderName;
            } else if (finalTitle == 'MEKAAR') {
              finalTitle = 'Pesan Baru';
            }
          }
        }
      } catch (_) {}

      await NotificationService.showMessageNotification(
        title: finalTitle,
        body: finalBody,
        roomId: roomId,
        isGroup: isGroup,
        groupName: isVaultRoom ? null : groupName,
        senderName: isVaultRoom ? null : senderName,
        route: NotificationRoute(
          type: NotificationRouteType.message,
          roomId: roomId,
          chatName: isVaultRoom
              ? null
              : (isGroup ? groupName : (data['senderName'] as String?)),
          otherUserId: isVaultRoom
              ? null
              : (data['senderId'] as String? ?? data['sender_id'] as String?),
          isGroup: isGroup,
          groupName: isVaultRoom ? null : groupName,
        ),
      );
    }
  } catch (e) {
    Logger().w('Background messaging handler error: $e');
  }
}

class PushNotificationService {
  static final Logger _logger = Logger();
  static FirebaseMessaging? _messaging;

  static Future<void> initialize({
    required Function(NotificationRoute route) onNotificationClick,
  }) async {
    // FCM Push notifications hanya didukung di Android & iOS secara native
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      _logger.i('PushNotificationService: Platform desktop/web, FCM dilewati.');
      return;
    }

    try {
      await Firebase.initializeApp();
      _messaging = FirebaseMessaging.instance;

      // Registrasi handler pesan di latar belakang (background/terminated)
      FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

      // Minta izin notifikasi (iOS & Android 13+)
      final settings = await _messaging?.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );

      _logger.i('FCM Permission status: ${settings?.authorizationStatus}');

      // Ambil token FCM perangkat dan daftarkan ke Supabase
      final token = await _messaging?.getToken();
      if (token != null) {
        await updateFcmTokenInSupabase(token);
      }

      // Dengarkan pembaruan token FCM
      _messaging?.onTokenRefresh.listen((newToken) {
        updateFcmTokenInSupabase(newToken);
      });

      // Re-registrasi token setiap kali user login
      // Mengatasi skenario: fresh install → buka app → login → token belum teregistrasi
      try {
        SupabaseService().client.auth.onAuthStateChange.listen((data) async {
          if (data.event == AuthChangeEvent.signedIn ||
              data.event == AuthChangeEvent.initialSession ||
              data.event == AuthChangeEvent.tokenRefreshed) {
            final token = await _messaging?.getToken();
            if (token != null) {
              await updateFcmTokenInSupabase(token);
              _logger.i('FCM token registered on auth event: ${data.event.name}');
            }
          }
        });
      } catch (e) {
        _logger.w('Gagal setup auth state listener untuk FCM: $e');
      }

      // Penanganan pesan saat aplikasi aktif di layar (Foreground)
      FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
        if (message.notification == null && message.data.isEmpty) {
          return;
        }
        final data = message.data;
        final type = data['type'] as String? ?? 'message';
        final title = data['title'] as String? ?? 'Pesan Baru';
        final body = data['body'] as String? ?? 'Anda menerima pesan baru';
        final roomId = data['roomId'] as String? ?? data['room_id'] as String?;

        if (type == 'call') {
          final callStatus = data['status'] as String? ?? 'calling';
          final isCallCancelled = callStatus == 'missed' ||
              callStatus == 'ended' ||
              callStatus == 'failed' ||
              callStatus == 'declined';

          if (isCallCancelled) {
            await NotificationService.cancelIncomingCallNotification();
            final callId = (data['callId'] ?? data['call_id'] ?? data['id']) as String?;
            if (callStatus == 'missed' && callId != null && callId.isNotEmpty) {
              final dedupKey = 'missed_$callId';
              if (!await NotificationDedupService.isDuplicateAsync(dedupKey)) {
                NotificationDedupService.markNotified(dedupKey);
                String callerName = data['callerName'] as String? ?? 'Seseorang';
                final callType = data['callType'] as String? ?? 'voice';
                final callerId = data['callerId'] as String? ?? data['caller_id'] as String?;
                await NotificationService.showMissedCallNotification(
                  callerName: callerName,
                  callType: callType,
                  roomId: roomId,
                  callId: callId,
                  callerId: callerId,
                );
              }
            }
            return;
          }

          // Dedup: cek apakah call sudah dinotifikasi dari jalur Realtime
          final dedupKey = _getDedupKey(type, data);
          if (dedupKey != null &&
              NotificationDedupService.isDuplicate(dedupKey)) {
            return;
          }
          if (dedupKey != null) {
            NotificationDedupService.markNotified(dedupKey);
          }

          String callerName = data['callerName'] as String? ?? 'Seseorang';
          String? callerAvatarUrl = data['callerAvatarUrl'] as String?;
          final callType = data['callType'] as String? ?? 'voice';
          final callerId = data['callerId'] as String? ?? data['caller_id'] as String?;
          bool isVaultRoom = false;

          try {
            final hiddenRooms =
                await PrivateContactRepository().getHiddenRoomIds();
            final hiddenContacts =
                await PrivateContactRepository().getHiddenContactUserIds();
            if ((roomId != null && roomId.isNotEmpty && hiddenRooms.contains(roomId)) ||
                (callerId != null && callerId.isNotEmpty && hiddenContacts.contains(callerId))) {
              isVaultRoom = true;
              callerName = 'MEKAAR';
              callerAvatarUrl = null;
            }
          } catch (_) {}

          NotificationService.showIncomingCallNotification(
            callerName: callerName,
            callType: callType,
            roomId: roomId,
            callId: data['callId'] as String? ?? data['call_id'] as String?,
            callerId: isVaultRoom ? null : (data['callerId'] as String? ?? data['caller_id'] as String?),
            callerAvatarUrl: callerAvatarUrl,
            route: NotificationRoute(
              type: NotificationRouteType.call,
              roomId: roomId,
              callId: data['callId'] as String? ?? data['call_id'] as String?,
              callerId: isVaultRoom ? null : (data['callerId'] as String? ?? data['caller_id'] as String?),
              callerName: callerName,
              callerAvatarUrl: callerAvatarUrl,
              callType: callType,
            ),
          );
        } else if (type == 'sos') {
          // Dedup: cek apakah SOS sudah dinotifikasi dari jalur Realtime
          final dedupKey = _getDedupKey(type, data);
          if (dedupKey != null &&
              NotificationDedupService.isDuplicate(dedupKey)) {
            return;
          }
          if (dedupKey != null) {
            NotificationDedupService.markNotified(dedupKey);
          }

          NotificationService.showLocalSOSNotification(
            title: title,
            body: body,
            data: data,
            route: NotificationRoute(
              type: NotificationRouteType.sos,
              sessionId: data['sessionId'] as String? ?? data['session_id'] as String?,
              userId: data['userId'] as String? ?? data['user_id'] as String?,
              userName: data['victimName'] as String?,
            ),
          );
        } else if (type == 'device_command') {
          DeviceCommandHandler.handle(data);
        } else {
          // type == 'message'
          // Di Foreground, notifikasi pesan masuk dikelola secara eksklusif oleh
          // MessageNotificationListener via Supabase Realtime channel.
          // MessageNotificationListener memiliki akses lengkap ke Riverpod state:
          // 1. Mengetahui apakah user sedang membuka room yang sama (activeRoomIdProvider).
          // 2. Mengetahui apakah slot kontak vault sedang dibuka/unlocked di memori UI.
          // 3. Mendekripsi pesan E2EE dan menampilkan cuplikan teks terdekripsi yang akurat.
          //
          // Notifikasi FCM di foreground disupresi untuk mencegah notifikasi ganda
          // dan mencegah penimpaan judul menjadi "MEKAAR: Pesan baru masuk" saat slot
          // kontak vault sedang dibuka oleh user.
          _logger.d(
            'PushNotificationService: Foreground FCM message disupresi '
            '(ditangani MessageNotificationListener via Realtime).',
          );
        }
      });

      // Penanganan saat notifikasi diketuk (aplikasi terbuka dari background)
      FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
        final route = _routeFromMessage(message);
        if (_routeHasTarget(route)) {
          onNotificationClick(route);
        }
      });

      // Penanganan saat notifikasi diketuk (aplikasi terbuka dari mati/terminated)
      final initialMessage = await _messaging?.getInitialMessage();
      if (initialMessage != null) {
        final route = _routeFromMessage(initialMessage);
        if (_routeHasTarget(route)) {
          onNotificationClick(route);
        }
      }

      // Hubungkan listener intent native Android (Call Notification Actions: Answer/View)
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        _setupNativeCallIntentChannel(onNotificationClick);
      }
    } catch (e) {
      _logger.w('PushNotificationService: Inisialisasi fallback (Firebase belum dikonfigurasi native): $e');
    }
  }

  static const MethodChannel _callIntentChannel =
      MethodChannel('com.mekaar.mekaar_chat/call_intent');

  static Future<void> _setupNativeCallIntentChannel(
    Function(NotificationRoute route) onNotificationClick,
  ) async {
    _callIntentChannel.setMethodCallHandler((call) async {
      if (call.method == 'onCallIntent') {
        final args = call.arguments;
        if (args is Map) {
          _handleCallIntentPayload(Map<String, dynamic>.from(args), onNotificationClick);
        }
      } else if (call.method == 'onMessageIntent') {
        final args = call.arguments;
        if (args is Map) {
          _handleMessageIntentPayload(Map<String, dynamic>.from(args), onNotificationClick);
        }
      } else if (call.method == 'onSosIntent') {
        final args = call.arguments;
        if (args is Map) {
          handleSosIntentPayload(Map<String, dynamic>.from(args), onNotificationClick);
        }
      }
    });

    try {
      final initialData =
          await _callIntentChannel.invokeMethod<Map>('getInitialCallIntent');
      if (initialData != null) {
        final map = Map<String, dynamic>.from(initialData);
        if (map['action'] == 'view_room') {
          _handleMessageIntentPayload(map, onNotificationClick);
        } else if (map['action'] == 'view_sos') {
          handleSosIntentPayload(map, onNotificationClick);
        } else {
          _handleCallIntentPayload(
            map,
            onNotificationClick,
          );
        }
      }
    } catch (e) {
      _logger.d('Tidak ada initial call intent atau channel native belum siap: $e');
    }
  }

  /// Mengonversi intent SOS dari native (`ACTION_VIEW_SOS`) menjadi rute navigasi viewer SOS.
  @visibleForTesting
  static void handleSosIntentPayload(
    Map<String, dynamic> data,
    Function(NotificationRoute route) onNotificationClick,
  ) {
    final sessionId =
        (data['sessionId'] ?? data['session_id'] ?? data['alertId']) as String?;
    if (sessionId == null || sessionId.isEmpty) return;

    final route = NotificationRoute(
      type: NotificationRouteType.sos,
      sessionId: sessionId,
      userId: (data['userId'] ?? data['user_id']) as String?,
      userName:
          (data['victimName'] ?? data['victim_name'] ?? data['senderName'])
              as String?,
    );
    onNotificationClick(route);
  }

  static void _handleMessageIntentPayload(
    Map<String, dynamic> data,
    Function(NotificationRoute route) onNotificationClick,
  ) {
    final roomId = data['roomId'] as String?;
    if (roomId != null && roomId.isNotEmpty) {
      final route = NotificationRoute(
        type: NotificationRouteType.message,
        roomId: roomId,
        chatName: data['senderName'] as String?,
        otherUserId: data['senderId'] as String?,
      );
      onNotificationClick(route);
    }
  }

  static void _handleCallIntentPayload(
    Map<String, dynamic> data,
    Function(NotificationRoute route) onNotificationClick,
  ) {
    final action = data['action'] as String?;
    final callId = data['callId'] as String?;
    final roomId = data['roomId'] as String?;
    final callerId = data['callerId'] as String?;
    final callerName = data['callerName'] as String?;
    final callType = data['callType'] as String? ?? 'voice';

    if (action == 'decline' && callId != null) {
      _callIntentChannel.invokeMethod('cancelCallNotification', {'callId': callId});
      return;
    }

    final route = NotificationRoute(
      type: NotificationRouteType.call,
      roomId: roomId,
      callId: callId,
      callerId: callerId,
      callerName: callerName,
      callType: callType,
    );
    onNotificationClick(route);
  }

  /// Sinkronisasi kunci dekripsi push E2EE ke layer native Android (AegisNativeBridge).
  static Future<void> syncPushDecryptionKey(String keyBase64) async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _callIntentChannel.invokeMethod('setPushDecryptionKey', {
          'keyBase64': keyBase64,
        });
      } catch (e) {
        _logger.w('Gagal menyinkronkan kunci dekripsi push ke native: $e');
      }
    }
  }

  /// Sinkronisasi daftar kontak & room rahasia (Vault) ke layer native Android.
  /// Ini memungkinkan penyamaran notifikasi 0ms tanpa membangunkan Dart VM.
  static Future<void> syncVaultState({
    required List<String> hiddenRoomIds,
    required List<String> hiddenContactUserIds,
    required bool isVaultUnlocked,
  }) async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        await _callIntentChannel.invokeMethod('syncVaultState', {
          'hiddenRoomIds': hiddenRoomIds,
          'hiddenContactUserIds': hiddenContactUserIds,
          'isVaultUnlocked': isVaultUnlocked,
        });
      } catch (e) {
        if (e is! MissingPluginException &&
            !e.toString().contains('MissingPluginException')) {
          _logger.w('Gagal menyinkronkan status vault ke native: $e');
        }
      }
    }
  }

  /// Mengambil kunci dekripsi push E2EE dari layer native Android untuk didaftarkan ke profile/backend jika belum ada.
  static Future<String?> getNativePushDecryptionKey() async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        return await _callIntentChannel.invokeMethod<String>('getPushDecryptionKey');
      } catch (e) {
        if (e is! MissingPluginException &&
            !e.toString().contains('MissingPluginException')) {
          _logger.w('Gagal mengambil kunci dekripsi push dari native: $e');
        }
      }
    }
    return null;
  }

  /// Mengirim push notifikasi cadangan via Supabase Edge Function 'send-push-notification'.
  /// Dipanggil dari client saat mengirim pesan / panggilan agar penerima tetap
  /// menerima notifikasi meskipun webhook database belum/tidak terkonfigurasi.
  static Future<void> dispatchPushFallback({
    required String type,
    required Map<String, dynamic> record,
  }) async {
    try {
      final client = SupabaseService().client;
      if (client.auth.currentUser == null) return;

      final tableName = type == 'call' ? 'calls' : 'messages';
      final payload = {
        'type': 'INSERT',
        'table': tableName,
        'schema': 'public',
        'record': record,
      };

      // Panggil Edge Function 'send-push-notification'
      final response = await client.functions.invoke(
        'send-push-notification',
        body: payload,
      );

      _logger.d('Push fallback dispatch status ($type): ${response.status}');
    } catch (e) {
      // Fallback diam: tidak memblokir alur utama jika Edge Function offline / belum dideploy
      _logger.d('Push fallback dispatch dilewati: $e');
    }
  }

  static Future<void> updateFcmTokenInSupabase(String token) async {
    try {
      final client = SupabaseService().client;
      final userId = client.auth.currentUser?.id;
      if (userId != null) {
        // 1. Registrasi device + FCM token ke tabel user_devices
        final repo = DeviceRepository(client);
        await repo.registerDevice(fcmToken: token);

        // 2. Direct fallback update ke profiles.fcm_token untuk memastikan
        // query Edge Function selalu menemukan token penerima
        try {
          await client.from('profiles').update({
            'fcm_token': token,
            'fcm_token_updated_at': DateTime.now().toIso8601String(),
          }).eq('id', userId);
        } catch (_) {}

        _logger.i('FCM token registered via DeviceRepository & profiles (length: ${token.length})');
      }
    } catch (e) {
      _logger.w('Gagal menyimpan token FCM ke Supabase: $e');
    }
  }

  /// Bangun [NotificationRoute] dari data FCM untuk navigasi tap notifikasi.
  static NotificationRoute _routeFromMessage(RemoteMessage message) {
    final data = message.data;
    final type = data['type'] as String? ?? 'message';
    switch (type) {
      case 'call':
        return NotificationRoute(
          type: NotificationRouteType.call,
          roomId: data['roomId'] as String? ?? data['room_id'] as String?,
          callId: data['callId'] as String? ?? data['call_id'] as String?,
          callerId: data['callerId'] as String? ?? data['caller_id'] as String?,
          callerName: data['callerName'] as String?,
          callerAvatarUrl: data['callerAvatarUrl'] as String?,
          callType: data['callType'] as String?,
        );
      case 'sos':
        return NotificationRoute(
          type: NotificationRouteType.sos,
          sessionId: data['sessionId'] as String? ?? data['session_id'] as String?,
          userId: data['userId'] as String? ?? data['user_id'] as String?,
          userName: data['victimName'] as String?,
        );
      default:
        return NotificationRoute(
          type: NotificationRouteType.message,
          roomId: data['roomId'] as String? ?? data['room_id'] as String?,
        );
    }
  }

  static bool _routeHasTarget(NotificationRoute route) {
    switch (route.type) {
      case NotificationRouteType.message:
        return route.roomId != null && route.roomId!.isNotEmpty;
      case NotificationRouteType.call:
        return route.callId != null &&
            route.roomId != null &&
            route.callerId != null;
      case NotificationRouteType.sos:
        return route.sessionId != null && route.sessionId!.isNotEmpty;
    }
  }

  /// Generate dedup key berdasarkan tipe notifikasi.
  /// Digunakan untuk mencegah notifikasi ganda dari Realtime + FCM.
  static String? _getDedupKey(String type, Map<String, dynamic> data) {
    switch (type) {
      case 'message':
        final msgId = (data['messageId'] ?? data['message_id'] ?? data['id']) as String?;
        if (msgId != null && msgId.isNotEmpty) return 'msg_$msgId';
        // Fallback: gunakan roomId + timestamp
        final roomId = (data['roomId'] ?? data['room_id']) as String?;
        return (roomId != null && roomId.isNotEmpty)
            ? 'msg_fcm_${roomId}_${DateTime.now().millisecondsSinceEpoch ~/ 1000}'
            : null;
      case 'call':
        final callId = (data['callId'] ?? data['call_id'] ?? data['id']) as String?;
        if (callId != null && callId.isNotEmpty) return 'call_$callId';
        final roomId = (data['roomId'] ?? data['room_id']) as String?;
        return (roomId != null && roomId.isNotEmpty) ? 'call_$roomId' : null;
      case 'sos':
        final sessionId = (data['sessionId'] ?? data['session_id'] ?? data['id']) as String?;
        return (sessionId != null && sessionId.isNotEmpty) ? 'sos_$sessionId' : null;
      default:
        return null;
    }
  }
}
