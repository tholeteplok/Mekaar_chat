import 'dart:async';
import 'package:app_links/app_links.dart';
import 'package:logger/logger.dart';
import 'supabase_service.dart';

/// Menangkap deep link mekaarchat://reset-password yang dikirim Supabase
/// lewat email reset password, lalu menukarnya jadi sesi pemulihan lewat
/// Supabase SDK. Navigasi ke layar set-password-baru TIDAK dilakukan di
/// sini -- itu didengarkan lewat Supabase.instance.client.auth.
/// onAuthStateChange (event passwordRecovery) di main.dart, karena
/// itulah sinyal resmi "link ini valid & sesi pemulihan aktif", bukan
/// sekadar "link ini ke-tap".
class DeepLinkService {
  static final Logger _logger = Logger();
  static final AppLinks _appLinks = AppLinks();
  static StreamSubscription<Uri>? _subscription;

  static String? _lastHandledUri;
  static DateTime? _lastHandledAt;
  static bool _pendingPasswordRecovery = false;

  /// Tandai adanya event pemulihan kata sandi sebelum Navigator siap (cold-start, PM-04).
  static void markPendingPasswordRecovery() {
    _pendingPasswordRecovery = true;
  }

  /// Konsumsi flag pemulihan kata sandi tertunda sekali saja.
  static bool consumePendingPasswordRecovery() {
    if (!_pendingPasswordRecovery) return false;
    _pendingPasswordRecovery = false;
    return true;
  }

  static bool isDuplicateUriForTest(String uriStr, DateTime now) {
    if (_lastHandledUri == uriStr &&
        _lastHandledAt != null &&
        now.difference(_lastHandledAt!) < const Duration(seconds: 3)) {
      return true;
    }
    _lastHandledUri = uriStr;
    _lastHandledAt = now;
    return false;
  }

  static Future<void> initialize() async {
    try {
      // Tangani cold-start: app dibuka PERTAMA KALI lewat link ini.
      final initialUri = await _appLinks.getInitialLink();
      if (initialUri != null) {
        await _handleUri(initialUri);
      }
    } catch (e) {
      _logger.w('DeepLinkService: gagal ambil initial link: $e');
    }

    // Tangani link yang datang SAAT app sudah berjalan (warm/background).
    _subscription = _appLinks.uriLinkStream.listen(
      _handleUri,
      onError: (e) => _logger.w('DeepLinkService: stream error: $e'),
    );
  }

  static Future<void> _handleUri(Uri uri) async {
    // PM-10: Jangan pernah log query/fragment URI pemulihan karena mengandung token/kode OTP.
    _logger.i('DeepLinkService: menerima URI scheme=${uri.scheme} host=${uri.host}');
    if (uri.scheme != 'mekaarchat' || uri.host != 'reset-password') {
      return; // bukan link yang kita tangani, abaikan
    }

    final rawKey = '${uri.scheme}://${uri.host}';
    if (isDuplicateUriForTest(rawKey, DateTime.now().toUtc())) {
      return;
    }

    try {
      // Menukar kode/token di URL jadi sesi Supabase aktif.
      await SupabaseService().client.auth.getSessionFromUrl(uri);
    } catch (e) {
      _logger.w('DeepLinkService: gagal tukar sesi dari URL pemulihan');
    }
  }

  static void dispose() {
    _subscription?.cancel();
    _subscription = null;
  }
}
