import 'package:flutter/foundation.dart';

/// WebRtcConfig — Sumber tunggal konfigurasi ICE & TURN untuk WebRTC.
/// Digunakan oleh seluruh layanan WebRTC di aplikasi (Panggilan 1:1 dan Emergency).
class WebRtcConfig {
  WebRtcConfig._();

  static const String _turnUrl = String.fromEnvironment('TURN_URL');
  static const String _turnUsername = String.fromEnvironment('TURN_USERNAME');
  static const String _turnCredential = String.fromEnvironment('TURN_CREDENTIAL');

  @visibleForTesting
  static int Function()? clockOverride;

  static int _nowEpoch() =>
      clockOverride?.call() ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);

  /// Entri TURN dinamis hasil cetak Edge Function (Cloudflare), diisi oleh
  /// TurnCredentialsService saat pengambilan berhasil.
  static Map<String, dynamic>? _dynamicTurnEntry;
  static int? _dynamicTurnExpiresAtEpoch;

  /// Notifier versi ketersediaan TURN dinamis agar UI (mis. SettingsScreen)
  /// dapat memperbarui status saklar Anti-IP Leak secara reaktif.
  static final ValueNotifier<int> dynamicTurnVersion = ValueNotifier<int>(0);

  /// Memeriksa apakah server TURN statis (`--dart-define=TURN_URL`) terkonfigurasi.
  static bool get hasTurnServer => _turnUrl.isNotEmpty;

  static Map<String, dynamic>? get _activeDynamicTurnEntry {
    final entry = _dynamicTurnEntry;
    if (entry == null) return null;
    final expiresAt = _dynamicTurnExpiresAtEpoch;
    if (expiresAt != null && _nowEpoch() >= expiresAt) {
      // Evict diam-diam saat kedaluwarsa tanpa notify selama build/getter.
      _dynamicTurnEntry = null;
      _dynamicTurnExpiresAtEpoch = null;
      return null;
    }
    return entry;
  }

  /// Memeriksa apakah entri TURN dinamis (Cloudflare) tersedia dan belum kedaluwarsa.
  static bool get hasDynamicTurn => _activeDynamicTurnEntry != null;

  /// Memeriksa apakah setidaknya satu sumber TURN privat (statis atau Cloudflare) aktif.
  static bool get hasAnyTurnServer => hasTurnServer || hasDynamicTurn;

  /// Menyimpan entri TURN dinamis beserta waktu kedaluwarsanya (epoch detik).
  static void setDynamicTurnEntry(
    Map<String, dynamic>? entry, {
    int? expiresAtEpoch,
  }) {
    if (entry == null) {
      clearDynamicTurnEntry();
      return;
    }
    if (expiresAtEpoch != null && _nowEpoch() >= expiresAtEpoch) {
      clearDynamicTurnEntry();
      return;
    }
    _dynamicTurnEntry = entry;
    _dynamicTurnExpiresAtEpoch = expiresAtEpoch;
    dynamicTurnVersion.value++;
  }

  /// Menghapus entri TURN dinamis dari memori (misalnya saat logout atau kedaluwarsa).
  static void clearDynamicTurnEntry() {
    final hadEntry =
        _dynamicTurnEntry != null || _dynamicTurnExpiresAtEpoch != null;
    _dynamicTurnEntry = null;
    _dynamicTurnExpiresAtEpoch = null;
    if (hadEntry) {
      dynamicTurnVersion.value++;
    }
  }

  /// Menentukan apakah kebijakan `relay`-only aman diaktifkan saat runtime
  /// (hanya aktif jika TURN privat statis atau dinamis tersedia, agar tidak
  /// memaksa relay publik fallback pada preferensi lama yang tersimpan).
  static bool resolveEffectiveRelayOnly({required bool userRequestedRelay}) =>
      userRequestedRelay && hasAnyTurnServer;

  /// Memperluas URL TURN statis menjadi varian UDP + TCP bila belum menyertakan
  /// parameter `transport=`, agar panggilan relay tetap dapat tersambung ketika
  /// UDP port 443 diblokir/difilter operator seluler (Temuan #18).
  static List<String> buildStaticTurnUrls(String rawTurnUrl) {
    final trimmed = rawTurnUrl.trim();
    if (trimmed.isEmpty) {
      return const <String>[];
    }
    if (trimmed.toLowerCase().contains('transport=')) {
      return <String>[trimmed];
    }
    final sep = trimmed.contains('?') ? '&' : '?';
    return <String>[trimmed, '$trimmed${sep}transport=tcp'];
  }

  /// Mengidentifikasi sumber server TURN aktif pada konfigurasi ICE final:
  /// `'cloudflare'`, `'static'`, `'openrelay'`, atau `'none'`.
  static String describeTurnSource(Map<String, dynamic> configuration) {
    final rawServers = configuration['iceServers'];
    if (rawServers is! List) {
      return 'none';
    }
    final turnUrls = <String>[];
    for (final entry in rawServers) {
      if (entry is! Map) continue;
      final rawUrls = entry['urls'];
      if (rawUrls is String) {
        final lower = rawUrls.trim().toLowerCase();
        if (lower.startsWith('turn:') || lower.startsWith('turns:')) {
          turnUrls.add(lower);
        }
      } else if (rawUrls is List) {
        for (final item in rawUrls) {
          final lower = item?.toString().trim().toLowerCase() ?? '';
          if (lower.startsWith('turn:') || lower.startsWith('turns:')) {
            turnUrls.add(lower);
          }
        }
      }
    }
    if (turnUrls.isEmpty) {
      return 'none';
    }
    if (turnUrls.any((u) => u.contains('turn.cloudflare.com'))) {
      return 'cloudflare';
    }
    if (turnUrls.any((u) => u.contains('openrelay.metered.ca'))) {
      return 'openrelay';
    }
    return 'static';
  }

  /// Membangun konfigurasi ICE servers terpusat.
  /// Prioritas: Cloudflare dynamic TURN > TURN statis (`--dart-define`) > fallback openrelay.
  /// Jika [relayOnly] bernilai true, hanya jalur TURN relay yang diizinkan
  /// guna mencegah kebocoran alamat IP publik/lokal ke peer (Anti-IP Leak).
  static Map<String, dynamic> buildIceConfiguration({
    bool relayOnly = false,
    Map<String, dynamic>? dynamicTurn,
  }) {
    final iceServers = <Map<String, dynamic>>[
      if (!relayOnly)
        {
          'urls': [
            'stun:stun.l.google.com:19302',
            'stun:stun1.l.google.com:19302',
            'stun:stun2.l.google.com:19302',
            'stun:stun3.l.google.com:19302',
            'stun:stun4.l.google.com:19302',
            'stun:stun.cloudflare.com:3478',
          ],
        },
    ];

    final effectiveDynamicTurn = dynamicTurn ?? _activeDynamicTurnEntry;
    if (dynamicTurn != null && !identical(dynamicTurn, _dynamicTurnEntry)) {
      setDynamicTurnEntry(dynamicTurn);
    }

    if (effectiveDynamicTurn != null) {
      // Prioritas 1: TURN Cloudflare dinamis hasil cetak Edge Function.
      iceServers.add(effectiveDynamicTurn);
    } else if (_turnUrl.isNotEmpty) {
      // Prioritas 2: TURN statis dari --dart-define (UDP default + fallback TCP).
      iceServers.add({
        'urls': buildStaticTurnUrls(_turnUrl),
        'username': _turnUsername,
        'credential': _turnCredential,
      });
    } else {
      // Prioritas 3: Fallback relay publik sementara bila TURN privat belum tersedia
      // agar panggilan lintas jaringan seluler (CGNAT / Symmetric NAT) tetap tersambung.
      iceServers.addAll(const [
        {
          'urls': 'turn:openrelay.metered.ca:80',
          'username': 'openrelayproject',
          'credential': 'openrelayproject',
        },
        {
          'urls': 'turn:openrelay.metered.ca:443',
          'username': 'openrelayproject',
          'credential': 'openrelayproject',
        },
        {
          'urls': 'turn:openrelay.metered.ca:443?transport=tcp',
          'username': 'openrelayproject',
          'credential': 'openrelayproject',
        },
      ]);
    }

    final config = <String, dynamic>{
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
    };

    if (relayOnly) {
      config['iceTransportPolicy'] = 'relay';
    }

    return config;
  }
}
