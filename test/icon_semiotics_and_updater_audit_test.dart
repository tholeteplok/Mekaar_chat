import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solar_icons/solar_icons.dart';
import 'package:mekaar_chat/core/constants/colors.dart';
import 'package:mekaar_chat/core/constants/icons.dart';
import 'package:mekaar_chat/core/providers/update_download_provider.dart';
import 'package:mekaar_chat/core/widgets/mekaar_floating_update_pill.dart';
import 'package:mekaar_chat/core/widgets/mekaar_update_bottom_sheet.dart';
import 'package:mekaar_chat/data/services/update_service.dart';

class _StubUpdateDownloadController extends UpdateDownloadController {
  _StubUpdateDownloadController(UpdateDownloadState initialState)
    : super(UpdateService()) {
    state = initialState;
  }
}

void main() {
  group('Audit Ikon Semiotika (IK-1 s.d. IK-8) & Updater (U-01 s.d. U-03)', () {
    test('IK-1, IK-6, IK-7, IK-8: MekaarIcons kanonis dan bebas alias legacy salah semantik', () {
      expect(MekaarIcons.delete, equals(SolarIconsOutline.trashBinMinimalistic));
      expect(MekaarIcons.checkBold, equals(SolarIconsBold.checkCircle));
      expect(MekaarIcons.videocamBold, equals(SolarIconsBold.videocamera));
      expect(MekaarIcons.micBold, equals(SolarIconsBold.microphone));
      expect(MekaarIcons.audioSpeaker, equals(SolarIconsBold.volumeLoud));

      final iconsSource = File('lib/core/constants/icons.dart').readAsStringSync();
      for (final forbidden in const [
        'micOffSmall',
        'videocamOffSmall',
        'videocamOffOutlined',
        'mobileData',
        'gMobiledata',
        'speakerOn',
        'speakerOff',
        'volumeUp =',
        'volumeDown =',
        'micSmall',
        'videocamOff =',
      ]) {
        expect(
          iconsSource.contains(forbidden),
          isFalse,
          reason: '$forbidden seharusnya sudah dihapus dari icons.dart',
        );
      }
    });

    testWidgets(
      'IK-1: MekaarIcons.videocamOffWidget merender kamera Bold + CustomPaint coretan diagonal',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: MekaarIcons.videocamOffWidget(
                  size: 24,
                  color: Colors.red,
                  cutColor: Colors.white,
                ),
              ),
            ),
          ),
        );

        expect(find.byIcon(SolarIconsBold.videocamera), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) => w is CustomPaint && w.size == const Size.square(24),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    test('IK-2 & IK-6: zero Solar muted di SOS dan zero trashBinTrash di lib/', () {
      final sosSource = File(
        'lib/features/sos/screens/sos_active_screen.dart',
      ).readAsStringSync();
      expect(
        RegExp(r'SolarIcons(Bold|Outline)\.muted').hasMatch(sosSource),
        isFalse,
      );
      expect(sosSource.contains('MekaarIcons.micOffWidget'), isTrue);

      final libDartFiles = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'));
      for (final file in libDartFiles) {
        final content = file.readAsStringSync();
        expect(
          content.contains('trashBinTrash'),
          isFalse,
          reason: '${file.path} masih mengandung trashBinTrash',
        );
      }
    });

    test('IK-3 (+ Celah #1): permukaan updater bebas sosCoral dan sosRed', () {
      for (final path in const [
        'lib/core/widgets/mekaar_update_bottom_sheet.dart',
        'lib/core/widgets/mekaar_floating_update_pill.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(
          source.contains('sosCoral'),
          isFalse,
          reason: '$path masih memakai sosCoral',
        );
        expect(
          source.contains('sosRed'),
          isFalse,
          reason: '$path masih memakai sosRed',
        );
      }
    });

    testWidgets(
      'IK-3, IK-4, IK-5: sheet updater merender pause saat jeda, MekaarIcons.warning saat wajib-update, dan warna kategori catatan baru',
      (tester) async {
        const info = AppUpdateInfo(
          hasUpdate: true,
          currentVersion: '2.7.27',
          latestVersion: '2.8.0',
          releaseName: 'MEKAAR v2.8.0',
          releaseNotes:
              '- Perbaikan: Riwayat panggilan PiP — Ringkas.\n- Tampilan: Tema komik baru — Detail.',
          downloadUrl: 'https://example.com/app.apk',
          htmlUrl: 'https://github.com/tholeteplok/Mekaar_chat/releases',
          isMandatory: true,
        );

        final pausedState = UpdateDownloadState(
          status: UpdateDownloadStatus.paused,
          progress: 0.45,
          receivedBytes: 45,
          totalBytes: 100,
          info: info,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              updateDownloadProvider.overrideWith(
                (_) => _StubUpdateDownloadController(pausedState),
              ),
            ],
            child: MaterialApp(
              theme: ThemeData.light(),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const MekaarFloatingUpdatePill(),
                        ElevatedButton(
                          onPressed: () => MekaarUpdateBottomSheet.show(
                            context: context,
                            info: info,
                          ),
                          child: const Text('Buka Sheet'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Buka Sheet'));
        await tester.pumpAndSettle();

        // IK-4: status jeda memakai glyph pause (bukan fileDownload)
        expect(find.byIcon(SolarIconsBold.pause), findsWidgets);
        // IK-5: banner wajib-update memakai MekaarIcons.warning (bukan shieldWarning)
        expect(find.byIcon(MekaarIcons.warning), findsOneWidget);
        expect(find.byIcon(SolarIconsBold.shieldWarning), findsNothing);

        // IK-3: dot kategori fix = blue, ui = purple
        final fixDotFinder = find.byWidgetPredicate((w) {
          if (w is! Container) return false;
          final dec = w.decoration;
          return dec is BoxDecoration &&
              dec.shape == BoxShape.circle &&
              dec.color == MekaarColors.blue;
        });
        final uiDotFinder = find.byWidgetPredicate((w) {
          if (w is! Container) return false;
          final dec = w.decoration;
          return dec is BoxDecoration &&
              dec.shape == BoxShape.circle &&
              dec.color == MekaarColors.purple;
        });
        expect(fixDotFinder, findsOneWidget);
        expect(uiDotFinder, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
