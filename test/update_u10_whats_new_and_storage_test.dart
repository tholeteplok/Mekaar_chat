import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/core/widgets/mekaar_update_bottom_sheet.dart';
import 'package:mekaar_chat/data/services/update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final updateService = UpdateService();
  const int mb = 1024 * 1024;

  group('U-10 Cek Ruang Kosong Sebelum Unduh APK', () {
    test('Margin menggunakan max(10%, 100 MB) untuk APK kecil & besar', () {
      // APK 55 MB -> 10% = 5.5 MB < 100 MB -> margin 100 MB -> 155 MB
      expect(
        UpdateService.computeRequiredStorageBytes(expectedTotalBytes: 55 * mb),
        155 * mb,
      );

      // APK 1.2 GB (1200 MB) -> 10% = 120 MB > 100 MB -> margin 120 MB -> 1320 MB
      expect(
        UpdateService.computeRequiredStorageBytes(
          expectedTotalBytes: 1200 * mb,
        ),
        1320 * mb,
      );

      // Expected size <= 0 -> 0
      expect(
        UpdateService.computeRequiredStorageBytes(expectedTotalBytes: 0),
        0,
      );
    });

    test('Perhitungan resume mengurangi byte yang sudah terunduh', () {
      // Total 55 MB, sudah ada 40 MB -> sisa 15 MB + margin 100 MB = 115 MB
      expect(
        UpdateService.computeRequiredStorageBytes(
          expectedTotalBytes: 55 * mb,
          existingBytes: 40 * mb,
        ),
        115 * mb,
      );
    });

    test('checkStorageSpaceForUpdate menolak dengan pesan berangka saat kurang',
        () async {
      final result = await updateService.checkStorageSpaceForUpdate(
        expectedTotalBytes: 55 * mb,
        availableBytesOverride: 80 * mb,
      );

      expect(result.hasEnoughSpace, isFalse);
      expect(result.requiredBytes, 155 * mb);
      expect(result.availableBytes, 80 * mb);
      expect(result.errorMessage, isNotNull);
      expect(result.errorMessage, contains('155.0 MB'));
      expect(result.errorMessage, contains('80.0 MB'));
      expect(result.errorMessage, contains('75.0 MB'));
      expect(result.errorMessage, contains('Dibutuhkan sekitar'));
      expect(result.errorMessage, contains('Kosongkan minimal'));
    });

    test('checkStorageSpaceForUpdate lolos saat ruang cukup atau null (fail-open)',
        () async {
      final okExact = await updateService.checkStorageSpaceForUpdate(
        expectedTotalBytes: 55 * mb,
        availableBytesOverride: 155 * mb,
      );
      expect(okExact.hasEnoughSpace, isTrue);
      expect(okExact.errorMessage, isNull);

      final failOpen = await updateService.checkStorageSpaceForUpdate(
        expectedTotalBytes: 55 * mb,
        availableBytesOverride: null,
      );
      expect(failOpen.hasEnoughSpace, isTrue);
    });

    test('downloadApk gagal dengan pesan berangka sebelum membuka koneksi HTTP',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('mekaar_u10_test_');
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (call) async => tempDir.path);

      try {
        await expectLater(
          () => updateService.downloadApk(
            downloadUrl:
                'https://github.com/tholeteplok/Mekaar_chat/releases/download/v2.0.0/app.apk',
            version: '2.0.0+10',
            expectedTotalBytes: 55 * mb,
            availableStorageBytesOverride: 90 * mb,
            onProgress: (_, _, _) {},
          ),
          throwsA(
            predicate<Object>(
              (e) =>
                  e.toString().contains('155.0 MB') &&
                  e.toString().contains('90.0 MB') &&
                  e.toString().contains('65.0 MB'),
            ),
          ),
        );
      } finally {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathChannel, null);
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });

  group('U-10 "Apa yang baru" Sekali Tampil Pasca-Pembaruan', () {
    test('Fresh install mencatat versi diam-diam tanpa memunculkan sheet',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final result = await updateService.checkAndConsumePostUpdateWhatsNew(
        currentVersionOverride: '1.9.0+9',
        prefsOverride: prefs,
      );

      expect(result, isNull);
      expect(prefs.getString(UpdateService.prefLastRunVersionKey), '1.9.0+9');
    });

    test('Versi sama atau downgrade mengembalikan null', () async {
      SharedPreferences.setMockInitialValues({
        UpdateService.prefLastRunVersionKey: '1.9.0+9',
      });
      final prefs = await SharedPreferences.getInstance();

      expect(
        await updateService.checkAndConsumePostUpdateWhatsNew(
          currentVersionOverride: '1.9.0+9',
          prefsOverride: prefs,
        ),
        isNull,
      );
      expect(
        await updateService.checkAndConsumePostUpdateWhatsNew(
          currentVersionOverride: '1.8.0+8',
          prefsOverride: prefs,
        ),
        isNull,
      );
    });

    test('Upgrade versi mengembalikan catatan tersimpan sekali lalu terkonsumsi',
        () async {
      SharedPreferences.setMockInitialValues({
        UpdateService.prefLastRunVersionKey: '1.9.0+9',
      });
      final prefs = await SharedPreferences.getInstance();

      await updateService.cacheReleaseNotesForVersion(
        version: 'v2.0.0+10',
        releaseNotes: 'feat: Cek ruang kosong\nfix: Perbaikan proxy rilis',
        prefsOverride: prefs,
      );

      final firstRun = await updateService.checkAndConsumePostUpdateWhatsNew(
        currentVersionOverride: '2.0.0+10',
        prefsOverride: prefs,
      );
      expect(firstRun, isNotNull);
      expect(firstRun!.version, '2.0.0+10');
      expect(firstRun.previousVersion, '1.9.0+9');
      expect(firstRun.releaseNotes, contains('Cek ruang kosong'));
      expect(prefs.getString(UpdateService.prefLastRunVersionKey), '2.0.0+10');

      // Pembukaan berikutnya tidak memunculkan sheet lagi
      final secondRun = await updateService.checkAndConsumePostUpdateWhatsNew(
        currentVersionOverride: '2.0.0+10',
        prefsOverride: prefs,
      );
      expect(secondRun, isNull);
    });

    test('Upgrade sideload tanpa cache menggunakan ringkasan fallback default',
        () async {
      SharedPreferences.setMockInitialValues({
        UpdateService.prefLastRunVersionKey: '1.9.0+9',
      });
      final prefs = await SharedPreferences.getInstance();

      final result = await updateService.checkAndConsumePostUpdateWhatsNew(
        currentVersionOverride: '2.0.0+10',
        prefsOverride: prefs,
      );

      expect(result, isNotNull);
      expect(result!.releaseNotes, contains('Pembaruan stabilitas'));
    });

    test(
      'PV-2: Cache tag polos ("v2.7.30") tetap cocok dengan versi perangkat ber-build ("2.7.30+1073")',
      () async {
        SharedPreferences.setMockInitialValues({
          UpdateService.prefLastRunVersionKey: '2.7.29+1072',
        });
        final prefs = await SharedPreferences.getInstance();

        await updateService.cacheReleaseNotesForVersion(
          version: 'v2.7.30',
          releaseNotes: '- Tampilan: Pembaruan ikon panggilan — Lebih jelas.',
          prefsOverride: prefs,
        );

        final firstRun = await updateService.checkAndConsumePostUpdateWhatsNew(
          currentVersionOverride: '2.7.30+1073',
          prefsOverride: prefs,
        );
        expect(firstRun, isNotNull);
        expect(firstRun!.releaseNotes, contains('Pembaruan ikon panggilan'));
        expect(
          firstRun.releaseNotes,
          isNot(contains('Pembaruan stabilitas')),
        );

        final secondRun = await updateService.checkAndConsumePostUpdateWhatsNew(
          currentVersionOverride: '2.7.30+1073',
          prefsOverride: prefs,
        );
        expect(secondRun, isNull);
      },
    );

    test(
      'PV-2: Cache versi lama ("2.7.29") tetap jatuh ke generik saat berjalan di "2.7.30+1073"',
      () async {
        SharedPreferences.setMockInitialValues({
          UpdateService.prefLastRunVersionKey: '2.7.29+1072',
        });
        final prefs = await SharedPreferences.getInstance();

        await updateService.cacheReleaseNotesForVersion(
          version: '2.7.29',
          releaseNotes: '- Perbaikan: Catatan versi lama',
          prefsOverride: prefs,
        );

        final result = await updateService.checkAndConsumePostUpdateWhatsNew(
          currentVersionOverride: '2.7.30+1073',
          prefsOverride: prefs,
        );
        expect(result, isNotNull);
        expect(result!.releaseNotes, contains('Pembaruan stabilitas'));
      },
    );
  });

  group('U-10 Widget Test MekaarUpdateBottomSheet.showWhatsNew', () {
    testWidgets('Merender judul, ringkasan terstruktur, dan menutup via Mengerti',
        (tester) async {
      const payload = PostUpdateWhatsNew(
        version: '2.0.0+10',
        previousVersion: '1.9.0+9',
        releaseNotes:
            'feat: Cek ruang kosong sebelum unduh APK\nfix: Proxy GitHub Releases via Edge Function',
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      MekaarUpdateBottomSheet.showWhatsNew(
                        context: context,
                        whatsNew: payload,
                      );
                    },
                    child: const Text('Buka WhatsNew'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Buka WhatsNew'));
      await tester.pumpAndSettle();

      expect(find.text('Apa yang baru di v2.0.0'), findsOneWidget);
      expect(find.text('Apa yang baru di v2.0.0+10'), findsNothing);
      expect(find.text('Diperbarui dari v1.9.0'), findsOneWidget);
      expect(find.textContaining('Cek ruang kosong'), findsOneWidget);
      expect(find.textContaining('Proxy GitHub Releases'), findsOneWidget);
      expect(find.text('Mengerti'), findsOneWidget);

      await tester.tap(find.text('Mengerti'));
      await tester.pumpAndSettle();

      expect(find.text('Apa yang baru di v2.0.0'), findsNothing);
    });

    testWidgets(
      'Updater hanya menampilkan poin ringkas, sedangkan pasca-install menampilkan judul + rincian lengkap',
      (tester) async {
        const structuredNotes =
            '- Tampilan: Pembaruan desain tema komik — Kertas halftone, kotak narasi, reaksi starburst, dan awan mengetik.';
        const info = AppUpdateInfo(
          hasUpdate: true,
          currentVersion: '2.7.27',
          latestVersion: '2.8.0',
          releaseName: 'MEKAAR v2.8.0',
          releaseNotes: structuredNotes,
          downloadUrl: 'https://example.com/app.apk',
          htmlUrl: 'https://github.com/tholeteplok/Mekaar_chat/releases',
        );
        const whatsNew = PostUpdateWhatsNew(
          version: '2.8.0',
          previousVersion: '2.7.27',
          releaseNotes: structuredNotes,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Column(
                    children: [
                      ElevatedButton(
                        onPressed: () => MekaarUpdateBottomSheet.show(
                          context: context,
                          info: info,
                        ),
                        child: const Text('Buka Updater'),
                      ),
                      ElevatedButton(
                        onPressed: () => MekaarUpdateBottomSheet.showWhatsNew(
                          context: context,
                          whatsNew: whatsNew,
                        ),
                        child: const Text('Buka PascaInstall'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Buka Updater'));
        await tester.pumpAndSettle();

        expect(find.text('Pembaruan desain tema komik'), findsOneWidget);
        expect(find.textContaining('Kertas halftone'), findsNothing);

        await tester.tap(find.text('Ingatkan Nanti'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Buka PascaInstall'));
        await tester.pumpAndSettle();

        expect(find.text('Pembaruan desain tema komik'), findsOneWidget);
        expect(find.textContaining('Kertas halftone'), findsOneWidget);
      },
    );
  });
}
