import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Layanan salinan clipboard terpusat untuk konten sensitif Mekaar (P-07).
///
/// Menandai salinan sebagai sensitif di Android 13+ (`ClipDescription.EXTRA_IS_SENSITIVE`)
/// melalui kanal native agar tidak muncul di pratinjau/popup clipboard OS, serta
/// menjadwalkan pembersihan clipboard otomatis setelah [defaultClearDelay] (45 detik).
class MekaarClipboardService {
  MekaarClipboardService._();

  static const MethodChannel _securityChannel = MethodChannel(
    'com.mekaar.mekaar_chat/security',
  );
  static const Duration defaultClearDelay = Duration(seconds: 45);

  static Timer? _clearTimer;

  /// Override penulisan clipboard khusus untuk pengujian unit/widget.
  @visibleForTesting
  static Future<void> Function(String text, {required bool sensitive})?
      writerOverride;

  @visibleForTesting
  static void cancelPendingClear() {
    _clearTimer?.cancel();
    _clearTimer = null;
  }

  static bool get _isFlutterTest =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  /// Menyalin teks sensitif ke clipboard dengan auto-clear terjadwal.
  static Future<void> copySensitive(
    String text, {
    Duration clearAfter = defaultClearDelay,
  }) async {
    _clearTimer?.cancel();
    await _writeToClipboard(text, sensitive: true);
    // Pada environment flutter_test tanpa override/durasi kustom, hindari menyisakan
    // Timer 45 detik yang menggantung di FakeAsync setelah widget tree selesai di-dispose.
    if (!_isFlutterTest ||
        writerOverride != null ||
        clearAfter != defaultClearDelay) {
      _clearTimer = Timer(clearAfter, () {
        _clearTimer = null;
        unawaited(clearClipboard());
      });
    }
  }

  /// Membersihkan isi clipboard (menimpa dengan string kosong / clearPrimaryClip).
  static Future<void> clearClipboard() async {
    _clearTimer?.cancel();
    _clearTimer = null;
    await _writeToClipboard('', sensitive: false, isClear: true);
  }

  static Future<void> _writeToClipboard(
    String text, {
    required bool sensitive,
    bool isClear = false,
  }) async {
    final override = writerOverride;
    if (override != null) {
      await override(text, sensitive: sensitive);
      return;
    }

    if (!kIsWeb &&
        !_isFlutterTest &&
        defaultTargetPlatform == TargetPlatform.android) {
      try {
        if (isClear) {
          await _securityChannel.invokeMethod<void>('clearClipboard');
        } else {
          await _securityChannel.invokeMethod<void>('copySensitiveText', {
            'text': text,
          });
        }
        return;
      } catch (_) {
        // Fallback aman ke Clipboard API Flutter bila kanal native tidak tersedia
      }
    }

    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {}
  }
}
