/// WebRtcConfig — Sumber tunggal konfigurasi ICE & TURN untuk WebRTC.
/// Digunakan oleh seluruh layanan WebRTC di aplikasi (Panggilan 1:1 dan Emergency).
class WebRtcConfig {
  WebRtcConfig._();

  static const String _turnUrl = String.fromEnvironment('TURN_URL');
  static const String _turnUsername = String.fromEnvironment('TURN_USERNAME');
  static const String _turnCredential = String.fromEnvironment('TURN_CREDENTIAL');

  /// Memeriksa apakah server TURN terkonfigurasi saat build.
  static bool get hasTurnServer => _turnUrl.isNotEmpty;

  /// Menentukan apakah kebijakan `relay`-only aman diaktifkan saat runtime
  /// (hanya aktif jika TURN privat terkonfigurasi, agar tidak memaksa
  /// relay publik fallback pada preferensi lama yang tersimpan).
  static bool resolveEffectiveRelayOnly({required bool userRequestedRelay}) =>
      userRequestedRelay && hasTurnServer;

  /// Membangun konfigurasi ICE servers terpusat.
  /// Jika [relayOnly] bernilai true, hanya jalur TURN relay yang diizinkan
  /// guna mencegah kebocoran alamat IP publik/lokal ke peer (Anti-IP Leak).
  /// Pada mode produksi, set --dart-define=TURN_URL=... (+ TURN_USERNAME, TURN_CREDENTIAL).
  static Map<String, dynamic> buildIceConfiguration({bool relayOnly = false}) {
    final iceServers = <Map<String, dynamic>>[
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

    if (_turnUrl.isNotEmpty) {
      iceServers.add({
        'urls': _turnUrl,
        'username': _turnUsername,
        'credential': _turnCredential,
      });
    } else {
      // Fallback relay publik sementara bila server TURN privat belum tersedia di --dart-define
      // agar panggilan lintas jaringan seluler (CGNAT / Symmetric NAT) tetap dapat tersambung.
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
