import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Status kepercayaan lokal atas sidik jari kunci E2EE lawan bicara (TOFU + verifikasi manual).
enum PeerKeyTrustStatus {
  unverified,
  verified,
  changedFromUnverified,
  changedFromVerified,
}

class PeerKeyTrustRecord {
  final String fingerprint;
  final bool isVerified;
  final DateTime? verifiedAtUtc;
  final String? acknowledgedChangedFingerprint;

  const PeerKeyTrustRecord({
    required this.fingerprint,
    required this.isVerified,
    this.verifiedAtUtc,
    this.acknowledgedChangedFingerprint,
  });

  factory PeerKeyTrustRecord.fromJson(Map<String, dynamic> json) {
    return PeerKeyTrustRecord(
      fingerprint: json['fingerprint'] as String? ?? '',
      isVerified: json['isVerified'] as bool? ?? false,
      verifiedAtUtc: json['verifiedAtUtc'] != null
          ? DateTime.tryParse(json['verifiedAtUtc'] as String)?.toUtc()
          : null,
      acknowledgedChangedFingerprint:
          json['acknowledgedChangedFingerprint'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'fingerprint': fingerprint,
        'isVerified': isVerified,
        'verifiedAtUtc': verifiedAtUtc?.toUtc().toIso8601String(),
        'acknowledgedChangedFingerprint': acknowledgedChangedFingerprint,
      };
}

class PeerKeyEvaluation {
  final PeerKeyTrustStatus status;
  final String currentFingerprint;
  final String? previousFingerprint;
  final DateTime? verifiedAtUtc;
  final bool shouldShowBanner;

  const PeerKeyEvaluation({
    required this.status,
    required this.currentFingerprint,
    this.previousFingerprint,
    this.verifiedAtUtc,
    required this.shouldShowBanner,
  });

  bool get isVerified => status == PeerKeyTrustStatus.verified;

  bool get hasKeyChanged =>
      status == PeerKeyTrustStatus.changedFromVerified ||
      status == PeerKeyTrustStatus.changedFromUnverified;
}

/// Menyimpan dan mengevaluasi verifikasi sidik jari E2EE serta perubahan kunci lawan bicara
/// secara lokal di perangkat (bukan di server, sehingga server tidak dapat memalsukan status terverifikasi).
class E2eeKeyTrustService {
  E2eeKeyTrustService._();
  static final E2eeKeyTrustService instance = E2eeKeyTrustService._();

  E2eeKeyTrustService.forTesting();

  String _storageKey(String ownerUserId, String peerUserId) =>
      'e2ee_key_trust_${ownerUserId}_$peerUserId';

  Future<PeerKeyTrustRecord?> _readRecord(
    String ownerUserId,
    String peerUserId,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey(ownerUserId, peerUserId));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final rec = PeerKeyTrustRecord.fromJson(decoded);
        if (rec.fingerprint.isNotEmpty) return rec;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _writeRecord(
    String ownerUserId,
    String peerUserId,
    PeerKeyTrustRecord record,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storageKey(ownerUserId, peerUserId),
        jsonEncode(record.toJson()),
      );
    } catch (_) {}
  }

  /// Mengevaluasi sidik jari kunci publik lawan bicara saat ini.
  /// - Pertama kali terlihat: langsung disematkan lokal (TOFU) sebagai `unverified`.
  /// - Sama dengan catatan tersimpan: `verified` atau `unverified`.
  /// - Berubah dari catatan tersimpan: `changedFromVerified` atau `changedFromUnverified`,
  ///   serta mengaktifkan `shouldShowBanner` jika kunci baru belum diakui pengguna.
  Future<PeerKeyEvaluation> evaluatePeerFingerprint({
    required String ownerUserId,
    required String peerUserId,
    required String currentFingerprint,
  }) async {
    final normalizedFp = currentFingerprint.trim();
    if (ownerUserId.isEmpty || peerUserId.isEmpty || normalizedFp.isEmpty) {
      return PeerKeyEvaluation(
        status: PeerKeyTrustStatus.unverified,
        currentFingerprint: normalizedFp,
        shouldShowBanner: false,
      );
    }

    final stored = await _readRecord(ownerUserId, peerUserId);
    if (stored == null) {
      await _writeRecord(
        ownerUserId,
        peerUserId,
        PeerKeyTrustRecord(
          fingerprint: normalizedFp,
          isVerified: false,
        ),
      );
      return PeerKeyEvaluation(
        status: PeerKeyTrustStatus.unverified,
        currentFingerprint: normalizedFp,
        shouldShowBanner: false,
      );
    }

    if (stored.fingerprint == normalizedFp) {
      return PeerKeyEvaluation(
        status: stored.isVerified
            ? PeerKeyTrustStatus.verified
            : PeerKeyTrustStatus.unverified,
        currentFingerprint: normalizedFp,
        verifiedAtUtc: stored.verifiedAtUtc,
        shouldShowBanner: false,
      );
    }

    final status = stored.isVerified
        ? PeerKeyTrustStatus.changedFromVerified
        : PeerKeyTrustStatus.changedFromUnverified;
    return PeerKeyEvaluation(
      status: status,
      currentFingerprint: normalizedFp,
      previousFingerprint: stored.fingerprint,
      verifiedAtUtc: stored.verifiedAtUtc,
      shouldShowBanner: stored.acknowledgedChangedFingerprint != normalizedFp,
    );
  }

  /// Menandai sidik jari saat ini sebagai Terverifikasi secara eksplisit oleh pengguna.
  Future<PeerKeyEvaluation> markVerified({
    required String ownerUserId,
    required String peerUserId,
    required String currentFingerprint,
  }) async {
    final normalizedFp = currentFingerprint.trim();
    final nowUtc = DateTime.now().toUtc();
    if (ownerUserId.isNotEmpty &&
        peerUserId.isNotEmpty &&
        normalizedFp.isNotEmpty) {
      await _writeRecord(
        ownerUserId,
        peerUserId,
        PeerKeyTrustRecord(
          fingerprint: normalizedFp,
          isVerified: true,
          verifiedAtUtc: nowUtc,
        ),
      );
    }
    return PeerKeyEvaluation(
      status: PeerKeyTrustStatus.verified,
      currentFingerprint: normalizedFp,
      verifiedAtUtc: nowUtc,
      shouldShowBanner: false,
    );
  }

  /// Mencabut status terverifikasi untuk sidik jari lawan bicara saat ini.
  Future<PeerKeyEvaluation> revokeVerification({
    required String ownerUserId,
    required String peerUserId,
    required String currentFingerprint,
  }) async {
    final normalizedFp = currentFingerprint.trim();
    if (ownerUserId.isNotEmpty &&
        peerUserId.isNotEmpty &&
        normalizedFp.isNotEmpty) {
      await _writeRecord(
        ownerUserId,
        peerUserId,
        PeerKeyTrustRecord(
          fingerprint: normalizedFp,
          isVerified: false,
        ),
      );
    }
    return PeerKeyEvaluation(
      status: PeerKeyTrustStatus.unverified,
      currentFingerprint: normalizedFp,
      shouldShowBanner: false,
    );
  }

  /// Menutup peringatan perubahan kunci untuk [currentFingerprint] di ruang obrolan.
  /// Jika sebelumnya berstatus `verified`, perubahan tetap ditandai di Info Kontak
  /// hingga pengguna memverifikasi ulang; jika `unverified`, catatan TOFU diperbarui.
  Future<void> acknowledgeKeyChange({
    required String ownerUserId,
    required String peerUserId,
    required String currentFingerprint,
  }) async {
    final normalizedFp = currentFingerprint.trim();
    if (ownerUserId.isEmpty || peerUserId.isEmpty || normalizedFp.isEmpty) {
      return;
    }
    final stored = await _readRecord(ownerUserId, peerUserId);
    if (stored == null) return;

    if (stored.isVerified) {
      await _writeRecord(
        ownerUserId,
        peerUserId,
        PeerKeyTrustRecord(
          fingerprint: stored.fingerprint,
          isVerified: true,
          verifiedAtUtc: stored.verifiedAtUtc,
          acknowledgedChangedFingerprint: normalizedFp,
        ),
      );
    } else {
      await _writeRecord(
        ownerUserId,
        peerUserId,
        PeerKeyTrustRecord(
          fingerprint: normalizedFp,
          isVerified: false,
        ),
      );
    }
  }
}
