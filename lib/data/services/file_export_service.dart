import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:path_provider/path_provider.dart';
import '../models/message_model.dart';
import 'e2ee_service.dart';
import 'media_upload_service.dart';

/// Service untuk menangani pengunduhan, dekripsi E2EE, ekspor ke folder
/// publik 'Download/Mekaar/', dan peluncuran viewer dokumen eksternal.
class FileExportService {
  static const MethodChannel _installerChannel =
      MethodChannel('com.mekaar.mekaar_chat/installer');

  static const Map<String, String> _mimeExtMap = {
    'image/jpeg': 'jpg',
    'image/png': 'png',
    'image/webp': 'webp',
    'image/gif': 'gif',
    'video/mp4': 'mp4',
    'video/quicktime': 'mov',
    'video/3gpp': '3gp',
    'audio/mp4': 'm4a',
    'audio/x-m4a': 'm4a',
    'audio/aac': 'm4a',
  };

  /// Kunci dekripsi media: file -> fileMeta.keyB64; lainnya -> JSON content['key'];
  /// fallback content mentah bila isEncrypted.
  static String resolveMediaKeyB64(Message message) {
    if (message.type == MessageType.file) {
      return message.fileMeta?.keyB64 ?? '';
    }
    final trimmed = message.content.trim();
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          return decoded['key'] as String? ?? '';
        }
      } catch (_) {}
    }
    return message.isEncrypted ? trimmed : '';
  }

  /// Nama & MIME ekspor kanonis anonim (EX-07).
  static ({String fileName, String? mimeType}) resolveExportMetadata(
    Message message, {
    List<int>? headerBytes,
  }) {
    if (message.type == MessageType.file) {
      final meta = message.fileMeta;
      return (
        fileName: meta?.fileName ?? 'dokumen',
        mimeType: meta?.mimeType,
      );
    }

    final local = message.createdAt.toLocal();
    final stamp = '${local.year.toString().padLeft(4, '0')}'
        '${local.month.toString().padLeft(2, '0')}'
        '${local.day.toString().padLeft(2, '0')}_'
        '${local.hour.toString().padLeft(2, '0')}'
        '${local.minute.toString().padLeft(2, '0')}'
        '${local.second.toString().padLeft(2, '0')}';

    final detectedMime = (headerBytes != null && headerBytes.isNotEmpty)
        ? lookupMimeType('x', headerBytes: headerBytes)
        : null;
    final detectedExt = detectedMime != null
        ? (_mimeExtMap[detectedMime] ?? extensionFromMime(detectedMime))
        : null;

    switch (message.type) {
      case MessageType.image:
        final ext = (detectedExt != null && detectedExt.isNotEmpty)
            ? detectedExt
            : 'jpg';
        return (
          fileName: 'mekaar_foto_$stamp.$ext',
          mimeType: detectedMime ?? 'image/jpeg',
        );
      case MessageType.video:
        final ext = (detectedExt != null && detectedExt.isNotEmpty)
            ? detectedExt
            : 'mp4';
        return (
          fileName: 'mekaar_video_$stamp.$ext',
          mimeType: detectedMime ?? 'video/mp4',
        );
      case MessageType.voice:
        final ext = (detectedExt != null && detectedExt.isNotEmpty)
            ? detectedExt
            : 'm4a';
        return (
          fileName: 'mekaar_suara_$stamp.$ext',
          mimeType: detectedMime ?? 'audio/mp4',
        );
      default:
        return (
          fileName: 'mekaar_berkas_$stamp',
          mimeType: detectedMime,
        );
    }
  }

  /// Mendekripsi dan mengunduh berkas pesan ke cache lokal (jika belum ada).
  static Future<File?> resolveOrDownloadFile(Message message) async {
    final mediaUrl = message.mediaUrl;
    if (mediaUrl == null || mediaUrl.isEmpty) return null;

    final keyB64 = resolveMediaKeyB64(message);

    // Cache file path
    final tempDir = await getTemporaryDirectory();
    final safeFileName = message.type == MessageType.file
        ? (message.fileMeta?.fileName ?? 'dokumen')
            .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        : 'media';
    final cachedFile =
        File('${tempDir.path}/mekaar_file_${message.id}_$safeFileName');

    if (await cachedFile.exists() && await cachedFile.length() > 0) {
      return cachedFile;
    }

    try {
      final bytes = await MediaUploadService.downloadChatMediaBytes(
        mediaUrl,
        timeout: const Duration(seconds: 60),
      );
      if (bytes == null || bytes.isEmpty) return null;

      if (keyB64.isNotEmpty) {
        final decryptedBytes = await E2eeService.instance.decryptMedia(bytes, keyB64);
        await cachedFile.writeAsBytes(decryptedBytes);
      } else {
        await cachedFile.writeAsBytes(bytes);
      }

      return cachedFile;
    } catch (_) {
      return null;
    }
  }

  /// Mengekspor berkas pesan terdekripsi ke Download/Mekaar/ dengan metadata
  /// kanonis yang sesuai tipe pesan (EX-07).
  static Future<String?> exportMessageToDownloads(
    Message message,
    File file,
  ) async {
    List<int>? headerBytes;
    try {
      final collected = <int>[];
      await for (final chunk in file.openRead(0, 32)) {
        collected.addAll(chunk);
        if (collected.length >= 32) break;
      }
      headerBytes = collected;
    } catch (_) {}

    final exportMeta = resolveExportMetadata(
      message,
      headerBytes: headerBytes,
    );
    return exportToMekaarDownloads(
      file: file,
      fileName: exportMeta.fileName,
      mimeType: exportMeta.mimeType,
    );
  }

  /// Mengekspor berkas yang telah didekripsi ke folder publik Download/Mekaar/
  static Future<String?> exportToMekaarDownloads({
    required File file,
    required String fileName,
    String? mimeType,
  }) async {
    final safeName = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

    if (Platform.isAndroid) {
      try {
        final result = await _installerChannel.invokeMethod<String>(
          'exportFileToMekaarDownloads',
          {
            'filePath': file.path,
            'fileName': safeName,
            'mimeType': mimeType,
          },
        );
        return result;
      } catch (_) {
        return null;
      }
    } else {
      // Platform lain (Windows/Linux/iOS/macOS)
      try {
        Directory? baseDir;
        if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
          baseDir = await getDownloadsDirectory();
        }
        baseDir ??= await getApplicationDocumentsDirectory();

        final mekaarDir = Directory('${baseDir.path}/Mekaar');
        if (!await mekaarDir.exists()) {
          await mekaarDir.create(recursive: true);
        }

        final targetFile = File('${mekaarDir.path}/$safeName');
        await file.copy(targetFile.path);
        return targetFile.path;
      } catch (_) {
        return null;
      }
    }
  }

  /// Membuka berkas dengan penampil dokumen bawaan sistem operasi.
  static Future<bool> openFileWithChooser({
    required File file,
    String? mimeType,
  }) async {
    if (Platform.isAndroid) {
      try {
        final result = await _installerChannel.invokeMethod<bool>(
          'openFileWithChooser',
          {
            'filePath': file.path,
            'mimeType': mimeType,
          },
        );
        return result ?? false;
      } catch (_) {
        return false;
      }
    } else if (Platform.isWindows) {
      try {
        await Process.run('explorer.exe', [file.path]);
        return true;
      } catch (_) {
        return false;
      }
    } else if (Platform.isLinux) {
      try {
        await Process.run('xdg-open', [file.path]);
        return true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }
}
