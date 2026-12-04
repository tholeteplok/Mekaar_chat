import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:logger/logger.dart';
import '../../src/rust/api/safety_signature.dart' as rust_sig;
import 'aegis_memory_guard_service.dart';
import 'aegis_shredder_service.dart';

/// Hasil pasangan kunci SOS (Anti-Spoofing Guardian Signature)
class SafetyKeyPair {
  /// ID slot memori aman di Aegis Memory Guard
  final BigInt keySlotId;

  /// Kunci publik Ed25519 (Base64) untuk verifikasi penerima / Guardian
  final String publicKeyB64;

  const SafetyKeyPair({
    required this.keySlotId,
    required this.publicKeyB64,
  });
}

/// Layanan penandatanganan dan verifikasi integritas paket darurat SOS (Aegis Safety Signature).
///
/// Menggunakan Ed25519 digital signature untuk mengamankan paket darurat dari serangan
/// modifikasi koordinat atau pemalsuan identitas (anti-spoofing). Private key disimpan
/// di dalam Aegis Memory Guard terisolasi dari heap GC.
class AegisSafetySignatureService {
  AegisSafetySignatureService._();
  static final AegisSafetySignatureService instance =
      AegisSafetySignatureService._();

  static final Logger _logger = Logger();
  static final Ed25519 _ed25519 = Ed25519();

  /// Membangun format string kanonikal dari paket darurat SOS.
  ///
  /// Format:
  /// `MEKAAR_SOS_V1:{senderId}:{isoTime}:{latitude}:{longitude}:{emergencyType}`
  static String buildCanonicalPayload({
    required String senderId,
    required DateTime timestamp,
    required double latitude,
    required double longitude,
    required String emergencyType,
  }) {
    final isoTime = timestamp.toUtc().toIso8601String();
    final latStr = latitude.toStringAsFixed(6);
    final lngStr = longitude.toStringAsFixed(6);
    return 'MEKAAR_SOS_V1:$senderId:$isoTime:$latStr:$lngStr:$emergencyType';
  }

  /// Menghasilkan pasangan kunci Ed25519 baru untuk pengirim SOS.
  /// Private key disimpan aman di Memory Guard (slotId).
  Future<SafetyKeyPair> generateKeyPair() async {
    await AegisShredderService.ensureInitialized();

    try {
      final res = await rust_sig.generateSosKeypair();
      return SafetyKeyPair(
        keySlotId: res.keySlotId,
        publicKeyB64: res.publicKeyB64,
      );
    } catch (e) {
      _logger.d('SafetySignature native tidak aktif, menggunakan Pure-Dart Fallback: $e');
      final keyPair = await _ed25519.newKeyPair();
      final seed = await keyPair.extractPrivateKeyBytes();
      final pubKey = await keyPair.extractPublicKey();

      final slotId = await AegisMemoryGuardService.instance.storeKey(seed);
      return SafetyKeyPair(
        keySlotId: slotId,
        publicKeyB64: base64Encode(pubKey.bytes),
      );
    }
  }

  /// Menandatangani paket data darurat kanonikal dengan Ed25519.
  /// Kunci privat ditarik langsung dari slot memori `keySlotId`.
  Future<String> signPayload({
    required String canonicalPayload,
    required BigInt keySlotId,
  }) async {
    await AegisShredderService.ensureInitialized();

    try {
      return await rust_sig.signSosPacket(
        canonicalPayload: canonicalPayload,
        keySlotId: keySlotId,
      );
    } catch (e) {
      _logger.d('Sign native tidak aktif, menggunakan Pure-Dart Fallback: $e');
      final rawKey = AegisMemoryGuardService.instance.getFallbackKey(keySlotId);
      if (rawKey == null) {
        throw StateError('Kunci rahasia untuk slot #$keySlotId tidak ditemukan di RAM');
      }

      final keyPair = await _ed25519.newKeyPairFromSeed(rawKey);
      final signature = await _ed25519.sign(
        utf8.encode(canonicalPayload),
        keyPair: keyPair,
      );
      return base64Encode(signature.bytes);
    }
  }

  /// Memverifikasi tanda tangan digital Ed25519 pada paket darurat kanonikal.
  /// Mengembalikan `true` jika tanda tangan valid dan tidak dimodifikasi.
  Future<bool> verifySignature({
    required String canonicalPayload,
    required String signatureB64,
    required String publicKeyB64,
  }) async {
    await AegisShredderService.ensureInitialized();

    try {
      return await rust_sig.verifySosPacket(
        canonicalPayload: canonicalPayload,
        signatureB64: signatureB64,
        publicKeyB64: publicKeyB64,
      );
    } catch (e) {
      _logger.d('Verify native tidak aktif, menggunakan Pure-Dart Fallback: $e');
      try {
        final pubKeyBytes = base64Decode(publicKeyB64);
        final sigBytes = base64Decode(signatureB64);

        if (pubKeyBytes.length != 32 || sigBytes.length != 64) {
          return false;
        }

        final publicKey = SimplePublicKey(pubKeyBytes, type: KeyPairType.ed25519);
        final signature = Signature(sigBytes, publicKey: publicKey);

        return await _ed25519.verify(
          utf8.encode(canonicalPayload),
          signature: signature,
        );
      } catch (_) {
        return false;
      }
    }
  }

  /// Peta pinning kunci publik per `session_id` untuk sesi SOS aktif (K-01).
  final Map<String, String> _pinnedSessionKeys = {};

  @visibleForTesting
  void clearPinnedSessions() => _pinnedSessionKeys.clear();

  /// Memverifikasi integritas ping SOS terhadap kunci sesi yang terpinning
  /// (`sessionPublicKeyB64` dari `sos_sessions.sos_public_key`, atau TOFU ping #1 per `sessionId`)
  /// sekaligus memastikan `canonical_payload` konsisten dengan kolom baris ping (`senderId`, `latitude`, `longitude`).
  Future<bool?> verifySessionPing({
    required String sessionId,
    required String expectedSenderId,
    String? sessionPublicKeyB64,
    required Map<String, dynamic> ping,
  }) async {
    final sig = ping['signature'] as String?;
    final pingPubKey = ping['public_key'] as String?;
    if (sig == null || sig.isEmpty) {
      return null;
    }

    final normalizedSessionKey = sessionPublicKeyB64?.trim();
    final pinnedInMemory = _pinnedSessionKeys[sessionId];
    final referenceKey = (normalizedSessionKey != null && normalizedSessionKey.isNotEmpty)
        ? normalizedSessionKey
        : (pinnedInMemory ?? pingPubKey?.trim());

    if (referenceKey == null || referenceKey.isEmpty) {
      return null;
    }

    // K-01: Jika ping membawa public_key, nilainya wajib identik dengan kunci sesi yang di-pin
    if (pingPubKey != null &&
        pingPubKey.trim().isNotEmpty &&
        pingPubKey.trim() != referenceKey) {
      return false;
    }

    final latNum = ping['latitude'] as num?;
    final lngNum = ping['longitude'] as num?;
    final tsStr = ping['timestamp'] as String?;
    if (latNum == null || lngNum == null || tsStr == null) {
      return false;
    }

    final lat = latNum.toDouble();
    final lng = lngNum.toDouble();
    final canonical = ping['canonical_payload'] as String?;
    final String payloadToVerify;

    if (canonical != null && canonical.isNotEmpty) {
      if (!canonical.startsWith('MEKAAR_SOS_V1:$expectedSenderId:')) {
        return false;
      }
      final parts = canonical.split(':');
      if (parts.length < 6) {
        return false;
      }
      // Bagian 0=MEKAAR_SOS_V1, 1=senderId, lalu ISO timestamp (mengandung ':'), diikuti lat, lng, emergencyType
      final cLat = double.tryParse(parts[parts.length - 3]);
      final cLng = double.tryParse(parts[parts.length - 2]);
      if (cLat == null ||
          cLng == null ||
          (cLat - lat).abs() > 1e-5 ||
          (cLng - lng).abs() > 1e-5) {
        return false;
      }
      payloadToVerify = canonical;
    } else {
      try {
        payloadToVerify = buildCanonicalPayload(
          senderId: expectedSenderId,
          timestamp: DateTime.parse(tsStr),
          latitude: lat,
          longitude: lng,
          emergencyType: 'sos',
        );
      } catch (_) {
        return false;
      }
    }

    final valid = await verifySignature(
      canonicalPayload: payloadToVerify,
      signatureB64: sig,
      publicKeyB64: referenceKey,
    );

    if (valid &&
        sessionId.isNotEmpty &&
        !_pinnedSessionKeys.containsKey(sessionId)) {
      _pinnedSessionKeys[sessionId] = referenceKey;
    }
    return valid;
  }
}
