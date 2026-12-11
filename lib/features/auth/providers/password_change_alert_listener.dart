import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logger/logger.dart';
import 'package:solar_icons/solar_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/constants/colors.dart';
import '../../../core/navigation/app_navigator.dart';
import '../../../core/routes/app_routes.dart';
import '../../../core/widgets/mekaar_dialog.dart';
import '../../../data/models/sos_session_model.dart';
import '../../../data/services/notification_service.dart';
import '../../sos/providers/sos_provider.dart';
import 'auth_provider.dart';

/// Listener Realtime untuk mendeteksi perubahan Kata Sandi (Password) dan
/// penegakan pembekuan akun (AP-04) dari perangkat/sesi lain.
///
/// Channel `postgres_changes` dikelola bersama oleh `AppRealtimeListener`
/// (satu channel global terpadu, bukan per-listener).
class PasswordChangeAlertListener {
  final Ref? _ref;
  final Logger _log = Logger();
  final Future<SOSSession?> Function()? _getActiveSosOverride;
  final Future<bool> Function()? _getDuressStatusOverride;
  final Future<void> Function()? _localSignOutOverride;
  final void Function(String? reason, String? suspendedAt)?
      _navigateSuspendedOverride;
  final Future<void> Function()? _triggerSecurityAlertOverride;
  final Duration _sosRetryDelay;
  final Duration _sosRecheckInterval;

  bool _disposed = false;
  bool _suspensionLockInProgress = false;
  bool _suspensionEnforced = false;
  String? _lastHandledSecurityEventMarker;
  Timer? _sosRecheckTimer;
  String? _pendingSuspensionReason;
  String? _pendingSuspensionAt;

  PasswordChangeAlertListener(
    Ref ref, {
    Future<SOSSession?> Function()? getActiveSosOverride,
    Future<bool> Function()? getDuressStatusOverride,
    Future<void> Function()? localSignOutOverride,
    void Function(String? reason, String? suspendedAt)?
        navigateSuspendedOverride,
    Future<void> Function()? triggerSecurityAlertOverride,
    Duration sosRetryDelay = const Duration(milliseconds: 400),
    Duration sosRecheckInterval = const Duration(seconds: 15),
  })  : _ref = ref,
        _getActiveSosOverride = getActiveSosOverride,
        _getDuressStatusOverride = getDuressStatusOverride,
        _localSignOutOverride = localSignOutOverride,
        _navigateSuspendedOverride = navigateSuspendedOverride,
        _triggerSecurityAlertOverride = triggerSecurityAlertOverride,
        _sosRetryDelay = sosRetryDelay,
        _sosRecheckInterval = sosRecheckInterval;

  @visibleForTesting
  PasswordChangeAlertListener.forTest({
    Future<SOSSession?> Function()? getActiveSosOverride,
    Future<bool> Function()? getDuressStatusOverride,
    Future<void> Function()? localSignOutOverride,
    void Function(String? reason, String? suspendedAt)?
        navigateSuspendedOverride,
    Future<void> Function()? triggerSecurityAlertOverride,
    Duration sosRetryDelay = Duration.zero,
    Duration sosRecheckInterval = const Duration(milliseconds: 50),
  })  : _ref = null,
        _getActiveSosOverride = getActiveSosOverride,
        _getDuressStatusOverride = getDuressStatusOverride,
        _localSignOutOverride = localSignOutOverride,
        _navigateSuspendedOverride = navigateSuspendedOverride,
        _triggerSecurityAlertOverride = triggerSecurityAlertOverride,
        _sosRetryDelay = sosRetryDelay,
        _sosRecheckInterval = sosRecheckInterval;

  /// Menentukan apakah payload perubahan `profiles.last_security_event`
  /// harus memicu alert keamanan tepat satu kali per peristiwa (PM-08).
  static bool shouldTriggerPasswordChangeAlert({
    required bool hasOldEventField,
    required String? oldEvent,
    required String? newEvent,
    required String? lastHandledMarker,
  }) {
    if (newEvent == null || newEvent.isEmpty) return false;
    final isPasswordEvent = newEvent == 'PASSWORD_CHANGED' ||
        newEvent == 'PASSWORD_UPDATE' ||
        newEvent.startsWith('PASSWORD_CHANGED:');
    if (!isPasswordEvent) return false;
    if (hasOldEventField && oldEvent == newEvent) return false;
    if (lastHandledMarker == newEvent) return false;
    return true;
  }

  /// Berlangganan perubahan Auth State lokal (bukan Realtime DB).
  /// Dipanggil oleh `AppRealtimeListener.start()`.
  void startAuthListener() {
    final ref = _ref;
    if (ref == null) return;
    final supabaseService = ref.read(supabaseServiceProvider);
    final userId = supabaseService.currentUserId;
    if (userId == null) {
      _log.w('PasswordChangeAlertListener: user belum login, skip.');
      return;
    }

    supabaseService.client.auth.onAuthStateChange.listen((data) {
      if (_disposed) return;
      if (data.event == AuthChangeEvent.userUpdated) {
        _log.i(
          'PasswordChangeAlertListener: Auth event USER_UPDATED terdeteksi.',
        );
      }
    });
  }

  /// Dipanggil oleh `AppRealtimeListener` saat ada UPDATE di tabel profiles
  /// milik user yang sedang login.
  Future<void> handleProfileUpdated(PostgresChangePayload payload) {
    return processProfileUpdate(
      oldRecord: payload.oldRecord,
      newRecord: payload.newRecord,
    );
  }

  Future<void> processProfileUpdate({
    required Map<String, dynamic> oldRecord,
    required Map<String, dynamic> newRecord,
  }) async {
    if (_disposed) return;

    // AP-04 / T-P2-8: Penegakan suspensi real-time fail-closed & cek ulang SOS
    final newRow = newRecord;
    final isSuspended = newRow['is_suspended'] as bool? ?? false;
    if (isSuspended) {
      await _handleSuspensionDetected(
        reason: newRow['suspension_reason'] as String?,
        suspendedAt: newRow['suspended_at'] as String?,
      );
      return;
    }

    final hasOldEventField = oldRecord.containsKey('last_security_event');
    final oldEvent = oldRecord['last_security_event'] as String?;
    final newEvent = newRecord['last_security_event'] as String?;

    if (shouldTriggerPasswordChangeAlert(
      hasOldEventField: hasOldEventField,
      oldEvent: oldEvent,
      newEvent: newEvent,
      lastHandledMarker: _lastHandledSecurityEventMarker,
    )) {
      _lastHandledSecurityEventMarker = newEvent;
      if (_triggerSecurityAlertOverride != null) {
        await _triggerSecurityAlertOverride();
      } else {
        await _triggerSecurityAlert();
      }
    }
  }

  Future<SOSSession?> _fetchActiveSosWithRetry() async {
    const maxAttempts = 3;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        if (_getActiveSosOverride != null) {
          return await _getActiveSosOverride();
        }
        return await _ref!.read(sosRepositoryProvider).getActiveSOS();
      } catch (e) {
        _log.w('SOS check gagal pada percobaan ${attempt + 1}/$maxAttempts: $e');
        if (attempt < maxAttempts - 1 && _sosRetryDelay > Duration.zero) {
          await Future.delayed(_sosRetryDelay);
        }
      }
    }
    // Fail-closed: jika pemeriksaan SOS gagal terus setelah retry,
    // jangan biarkan sesi tersuspensi lolos tanpa penegakan.
    return null;
  }

  Future<bool> _isDuressActiveSafe() async {
    try {
      if (_getDuressStatusOverride != null) {
        return await _getDuressStatusOverride();
      }
      return await _ref!.read(authRepositoryProvider).getDuressUnlockStatus();
    } catch (_) {
      return false;
    }
  }

  Future<void> _handleSuspensionDetected({
    required String? reason,
    required String? suspendedAt,
  }) async {
    if (_disposed || _suspensionEnforced || _suspensionLockInProgress) return;
    _suspensionLockInProgress = true;
    try {
      final activeSos = await _fetchActiveSosWithRetry();
      final isDuress = await _isDuressActiveSafe();
      if (_disposed || _suspensionEnforced) return;

      if (activeSos != null || isDuress) {
        _pendingSuspensionReason = reason;
        _pendingSuspensionAt = suspendedAt;
        _scheduleSosRecheck();
        return;
      }

      await _enforceSuspensionLockout(reason: reason, suspendedAt: suspendedAt);
    } finally {
      _suspensionLockInProgress = false;
    }
  }

  void _scheduleSosRecheck() {
    if (_disposed || _suspensionEnforced || _sosRecheckTimer != null) return;
    _sosRecheckTimer = Timer.periodic(_sosRecheckInterval, (timer) async {
      if (_disposed || _suspensionEnforced) {
        timer.cancel();
        _sosRecheckTimer = null;
        return;
      }
      if (_suspensionLockInProgress) return;
      _suspensionLockInProgress = true;
      try {
        final activeSos = await _fetchActiveSosWithRetry();
        final isDuress = await _isDuressActiveSafe();
        if (_disposed || _suspensionEnforced) return;
        if (activeSos == null && !isDuress) {
          await _enforceSuspensionLockout(
            reason: _pendingSuspensionReason,
            suspendedAt: _pendingSuspensionAt,
          );
        }
      } finally {
        _suspensionLockInProgress = false;
      }
    });
  }

  Future<void> _enforceSuspensionLockout({
    required String? reason,
    required String? suspendedAt,
  }) async {
    if (_disposed || _suspensionEnforced) return;
    _suspensionEnforced = true;
    _sosRecheckTimer?.cancel();
    _sosRecheckTimer = null;

    try {
      if (_localSignOutOverride != null) {
        await _localSignOutOverride();
      } else if (_ref != null) {
        await _ref
            .read(supabaseServiceProvider)
            .client
            .auth
            .signOut(scope: SignOutScope.local);
      }
    } catch (e) {
      _log.w('Gagal signOut lokal saat suspensi ditegakkan: $e');
    }

    if (_disposed) return;

    if (_navigateSuspendedOverride != null) {
      _navigateSuspendedOverride(reason, suspendedAt);
      return;
    }

    AppNavigator.navigatorKey.currentState?.pushNamedAndRemoveUntil(
      AppRoutes.accountSuspended,
      (route) => false,
      arguments: {
        'reason': reason,
        'suspendedAt': suspendedAt,
      },
    );
  }

  Future<void> _triggerSecurityAlert() async {
    _log.w('🚨 PASSWORD CHANGE DETECTED FROM OTHER DEVICE!');

    await NotificationService.showNormalNotification(
      title: '🚨 PERINGATAN KEAMANAN AKUN',
      body:
          'Kata sandi Anda baru saja diubah di perangkat lain. Ketuk untuk mengamankan akun.',
    );

    final context = AppNavigator.currentContext;
    if (context == null || !context.mounted) return;

    MekaarDialog.showConfirmation(
      context: context,
      title: '🚨 Password Diubah di Sesi Lain',
      message:
          'Sistem mendeteksi bahwa kata sandi akun Mekaar Anda baru saja diubah melalui perangkat/sesi lain.\n\nDemi keamanan data & pesan E2EE Anda, harap verifikasi identitas atau keluar dari sesi ini.',
      icon: const Icon(
        SolarIconsOutline.shieldWarning,
        color: MekaarColors.sosRed,
        size: 28,
      ),
      barrierDismissible: false,
      isDestructive: true,
      actions: [
        TextButton(
          onPressed: () async {
            Navigator.of(context).pop();
            await _ref?.read(authProvider.notifier).logout();
          },
          child: const Text(
            'Keluar Sekarang',
            style: TextStyle(color: MekaarColors.sosRed),
          ),
        ),
        ElevatedButton(
          onPressed: () {
            Navigator.of(context).pop();
            Navigator.pushNamed(
              context,
              AppRoutes.pin,
              arguments: false,
            );
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: MekaarColors.accentOf(context),
          ),
          child: const Text('Verifikasi PIN'),
        ),
      ],
    );
  }

  void dispose() {
    _disposed = true;
    _sosRecheckTimer?.cancel();
    _sosRecheckTimer = null;
  }
}

final passwordChangeAlertListenerProvider =
    Provider<PasswordChangeAlertListener>((ref) {
  final listener = PasswordChangeAlertListener(ref);
  ref.onDispose(listener.dispose);
  return listener;
});
