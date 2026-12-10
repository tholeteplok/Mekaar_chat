import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:video_compress/video_compress.dart';
import 'aegis_shredder_service.dart';

/// Pengecualian khusus saat sanitasi metadata/EXIF atau kompresi media gagal
/// sehingga pengiriman harus digagalkan secara fail-closed (tidak mengirim
/// berkas mentah yang berisiko masih membawa koordinat GPS atau metadata kamera).
class MediaSanitizationException implements Exception {
  final String message;

  const MediaSanitizationException(this.message);

  @override
  String toString() => message;
}

class MediaCompressor {
  MediaCompressor._();

  static const int maxImageDimension = 1920;
  static const int imageQuality = 70;
  static const int pngToJpegThreshold = 500 * 1024; // 500KB
  static const int voiceBitrateThreshold = 1024 * 1024; // 1MB
  static const int maxVideoDurationSec = 180; // 3 menit

  static final Set<String> _sanitizedImagePaths = <String>{};
  static final Set<String> _sanitizedVideoPaths = <String>{};

  @visibleForTesting
  static Future<XFile?> Function(
    String path,
    String targetPath, {
    required CompressFormat format,
    required int quality,
    required int minWidth,
    required int minHeight,
    required bool keepExif,
    required bool autoCorrectionAngle,
  })? debugImageCompressorOverride;

  @visibleForTesting
  static Future<File?> Function(String path)? debugVideoCompressorOverride;

  @visibleForTesting
  static void resetTestOverrides() {
    debugImageCompressorOverride = null;
    debugVideoCompressorOverride = null;
    _sanitizedImagePaths.clear();
    _sanitizedVideoPaths.clear();
  }

  static bool isAlreadySanitizedImage(File file) {
    final normalized = file.absolute.path;
    return _sanitizedImagePaths.contains(normalized) ||
        normalized.endsWith('_compressed.jpg');
  }

  static bool isAlreadySanitizedVideo(File file) {
    return _sanitizedVideoPaths.contains(file.absolute.path);
  }

  static Future<File> compressImage(
    File file, {
    bool shredOriginal = true,
  }) async {
    final ext = file.path.split('.').last.toLowerCase();
    final originalSize = await file.length();

    int quality = imageQuality;
    if (ext == 'png' && originalSize > pngToJpegThreshold) {
      quality = 65;
    }

    final targetPath = '${file.absolute.path}_compressed.jpg';
    final XFile? result;
    try {
      final override = debugImageCompressorOverride;
      if (override != null) {
        result = await override(
          file.absolute.path,
          targetPath,
          format: CompressFormat.jpeg,
          quality: quality,
          minWidth: maxImageDimension,
          minHeight: maxImageDimension,
          keepExif: false,
          autoCorrectionAngle: true,
        );
      } else {
        result = await FlutterImageCompress.compressAndGetFile(
          file.absolute.path,
          targetPath,
          format: CompressFormat.jpeg,
          quality: quality,
          minWidth: maxImageDimension,
          minHeight: maxImageDimension,
          keepExif: false,
          autoCorrectionAngle: true,
        );
      }
    } on MediaSanitizationException {
      rethrow;
    } catch (_) {
      throw const MediaSanitizationException(
        'Gagal memproses foto dengan aman. Coba lagi atau kirim sebagai Dokumen jika ingin mengirim berkas asli.',
      );
    }

    if (result == null) {
      throw const MediaSanitizationException(
        'Gagal memproses foto dengan aman. Coba lagi atau kirim sebagai Dokumen jika ingin mengirim berkas asli.',
      );
    }

    final compressedFile = File(result.path);
    _sanitizedImagePaths.add(compressedFile.absolute.path);

    // EX-05 fail-closed: Selalu pertahankan berkas hasil kompresi tanpa EXIF
    // meski ukurannya lebih besar dari berkas sumber.
    if (shredOriginal && compressedFile.absolute.path != file.absolute.path) {
      await AegisShredderService.instance.shredFile(file.path);
    }
    return compressedFile;
  }

  static Future<File> compressVideo(
    File file, {
    bool shredOriginal = true,
  }) async {
    final File? compressedFile;
    try {
      final override = debugVideoCompressorOverride;
      if (override != null) {
        compressedFile = await override(file.path);
      } else {
        final info = await VideoCompress.compressVideo(
          file.path,
          quality: VideoQuality.Res640x480Quality,
          deleteOrigin: false,
        );
        compressedFile = info?.file;
      }
    } on MediaSanitizationException {
      rethrow;
    } catch (_) {
      throw const MediaSanitizationException(
        'Gagal memproses video dengan aman. Coba lagi atau kirim sebagai Dokumen jika ingin mengirim berkas asli.',
      );
    }

    if (compressedFile == null) {
      throw const MediaSanitizationException(
        'Gagal memproses video dengan aman. Coba lagi atau kirim sebagai Dokumen jika ingin mengirim berkas asli.',
      );
    }

    _sanitizedVideoPaths.add(compressedFile.absolute.path);

    // EX-05 fail-closed: Selalu pertahankan container video hasil re-encode
    // agar metadata GPS/kamera tidak bocor meski ukuran berkas membesar.
    if (shredOriginal && compressedFile.absolute.path != file.absolute.path) {
      await AegisShredderService.instance.shredFile(file.path);
    }
    return compressedFile;
  }

  static Future<File> compressAudio(File file) async {
    final originalSize = await file.length();
    if (originalSize <= voiceBitrateThreshold) return file;

    // Voice notes: use flutter_image_compress won't work for audio.
    // For m4a/aac files we return original since re-encoding requires
    // a full audio processing pipeline. The record package already
    // encodes at 128kbps AAC which is reasonable.
    // Future enhancement: integrate ffmpeg_kit_flutter for audio transcode.
    return file;
  }

  static Future<File> compress(File file) async {
    final ext = file.path.split('.').last.toLowerCase();
    final imageExts = {'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif'};
    final videoExts = {'mp4', 'mov', 'avi', 'mkv', '3gp'};
    final audioExts = {'m4a', 'aac', 'mp3', 'wav'};

    if (imageExts.contains(ext)) {
      return compressImage(file);
    }
    if (videoExts.contains(ext)) {
      return compressVideo(file);
    }
    if (audioExts.contains(ext)) {
      return compressAudio(file);
    }
    return file;
  }

  static String? estimateCompression(File original, File compressed) {
    final orig = original.lengthSync();
    final comp = compressed.lengthSync();
    if (comp >= orig) return null;
    final pct = ((1 - comp / orig) * 100).round();
    return '$pct% lebih kecil';
  }
}
