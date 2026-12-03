import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:mekaar_chat/core/providers/update_download_provider.dart';
import 'package:mekaar_chat/data/services/update_service.dart';

void main() {
  group('Gelombang 1 — Integritas Pembaruan (U-01, U-06, U-07)', () {
    test('parseSha256Digest menormalisasi format sha256: dan menolak input invalid', () {
      const validHex =
          'a1b2c3d4e5f60718293a4b5c6d7e8f90123456789abcdef0123456789abcdef0';
      expect(
        UpdateService.parseSha256Digest('sha256:${validHex.toUpperCase()}'),
        validHex,
      );
      expect(UpdateService.parseSha256Digest('  $validHex  '), validHex);
      expect(UpdateService.parseSha256Digest('sha256:short'), isNull);
      expect(UpdateService.parseSha256Digest('md5:$validHex'), isNull);
      expect(UpdateService.parseSha256Digest(''), isNull);
      expect(UpdateService.parseSha256Digest(null), isNull);
    });

    test('isAllowedDownloadUrl hanya mengizinkan HTTPS dari domain GitHub/CDN resmi', () {
      expect(
        UpdateService.isAllowedDownloadUrl(
          'https://github.com/tholeteplok/Mekaar_chat/releases/download/v2.7.6/Mekaar.apk',
        ),
        isTrue,
      );
      expect(
        UpdateService.isAllowedDownloadUrl(
          'https://objects.githubusercontent.com/github-production-release-asset-2e65be/123?X-Amz-Signature=abc',
        ),
        isTrue,
      );
      expect(
        UpdateService.isAllowedDownloadUrl(
          'https://release-assets.githubusercontent.com/github-production-release-asset/123',
        ),
        isTrue,
      );
      expect(
        UpdateService.isAllowedDownloadUrl(
          'https://github-production-release-asset-2e65be.s3.amazonaws.com/asset.apk',
        ),
        isTrue,
      );

      // Penolakan skema tidak aman & host asing
      expect(
        UpdateService.isAllowedDownloadUrl(
          'http://github.com/tholeteplok/Mekaar_chat/releases/download/v2.7.6/Mekaar.apk',
        ),
        isFalse,
      );
      expect(
        UpdateService.isAllowedDownloadUrl('https://evil.example.com/Mekaar.apk'),
        isFalse,
      );
      expect(
        UpdateService.isAllowedDownloadUrl('ftp://github.com/Mekaar.apk'),
        isFalse,
      );
      expect(UpdateService.isAllowedDownloadUrl('   '), isFalse);
    });

    test('verifyApkFile memverifikasi SHA-256 berkas ZIP terhadap digest rilis', () async {
      final tempDir = await Directory.systemTemp.createTemp('mekaar_apk_test_');
      try {
        final file = File('${tempDir.path}/dummy_update.apk');
        // Buat berkas 1 MB dengan magic header ZIP (PK\x03\x04) & EOCD tail (PK\x05\x06)
        final bytes = Uint8List(1024 * 1024 + 32);
        bytes[0] = 0x50;
        bytes[1] = 0x4B;
        bytes[2] = 0x03;
        bytes[3] = 0x04;
        final tailOffset = bytes.length - 10;
        bytes[tailOffset] = 0x50;
        bytes[tailOffset + 1] = 0x4B;
        bytes[tailOffset + 2] = 0x05;
        bytes[tailOffset + 3] = 0x06;
        await file.writeAsBytes(bytes, flush: true);

        final expectedDigest = await UpdateService.computeFileSha256(file);
        final service = UpdateService();

        expect(
          await service.verifyApkFile(
            file,
            expectedBytes: bytes.length,
            expectedSha256: 'sha256:$expectedDigest',
          ),
          isTrue,
        );

        const wrongDigest =
            '0000000000000000000000000000000000000000000000000000000000000000';
        expect(
          await service.verifyApkFile(
            file,
            expectedBytes: bytes.length,
            expectedSha256: 'sha256:$wrongDigest',
          ),
          isFalse,
        );
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('UpdateDownloadController menolak unduhan APK bila isInAppInstallSupported == false', () async {
      final controller = UpdateDownloadController(UpdateService());
      const devOrIosInfo = AppUpdateInfo(
        hasUpdate: true,
        currentVersion: '2.7.6+1',
        latestVersion: 'v2.7.7',
        releaseName: 'MEKAAR v2.7.7',
        releaseNotes: '- Perbaikan',
        downloadUrl: 'https://github.com/tholeteplok/Mekaar_chat/releases',
        htmlUrl: 'https://github.com/tholeteplok/Mekaar_chat/releases',
        isInAppInstallSupported: false,
      );

      await controller.startDownload(devOrIosInfo);
      expect(controller.state.status, equals(UpdateDownloadStatus.error));
      expect(controller.state.isDownloading, isFalse);
    });
  });
}
