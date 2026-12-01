import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../core/widgets/bubbles/bubble_media_helper.dart';

/// Ringkasan penggunaan cache media terdekripsi lokal.
class LocalStorageUsageSnapshot {
  final int mediaCacheBytes;
  final int mediaCacheFileCount;

  const LocalStorageUsageSnapshot({
    required this.mediaCacheBytes,
    required this.mediaCacheFileCount,
  });

  String get formattedSize => LocalStorageUsageService.formatBytes(mediaCacheBytes);
}

/// Mengukur dan membersihkan berkas cache media terdekripsi (`decrypted_*`)
/// di direktori temporer perangkat tanpa menyentuh database riwayat obrolan
/// (SQLCipher) maupun berkas di dalam Brankas.
class LocalStorageUsageService {
  final Future<Directory> Function() _tempDirProvider;

  LocalStorageUsageService({
    Future<Directory> Function()? tempDirProvider,
  }) : _tempDirProvider = tempDirProvider ?? getTemporaryDirectory;

  static const String decryptedCachePrefix = 'decrypted_';

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    final gb = mb / 1024;
    return '${gb.toStringAsFixed(2)} GB';
  }

  bool _isMediaCacheFile(FileSystemEntity entity) {
    if (entity is! File) return false;
    final name = entity.uri.pathSegments.isNotEmpty
        ? entity.uri.pathSegments.last
        : entity.path.split(Platform.pathSeparator).last;
    return name.startsWith(decryptedCachePrefix);
  }

  Future<LocalStorageUsageSnapshot> measureMediaCache() async {
    try {
      final dir = await _tempDirProvider();
      if (!await dir.exists()) {
        return const LocalStorageUsageSnapshot(
          mediaCacheBytes: 0,
          mediaCacheFileCount: 0,
        );
      }

      int totalBytes = 0;
      int fileCount = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (!_isMediaCacheFile(entity)) continue;
        try {
          totalBytes += await (entity as File).length();
          fileCount++;
        } catch (_) {}
      }

      return LocalStorageUsageSnapshot(
        mediaCacheBytes: totalBytes,
        mediaCacheFileCount: fileCount,
      );
    } catch (_) {
      return const LocalStorageUsageSnapshot(
        mediaCacheBytes: 0,
        mediaCacheFileCount: 0,
      );
    }
  }

  Future<int> clearMediaCache() async {
    int deletedCount = 0;
    try {
      final dir = await _tempDirProvider();
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (!_isMediaCacheFile(entity)) continue;
          try {
            await (entity as File).delete();
            deletedCount++;
          } catch (_) {}
        }
      }
    } catch (_) {}

    clearDecryptedMediaMemoryCache();
    return deletedCount;
  }
}
