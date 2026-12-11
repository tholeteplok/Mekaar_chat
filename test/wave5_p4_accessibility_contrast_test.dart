import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mekaar_chat/core/constants/colors.dart';
import 'package:mekaar_chat/core/constants/themes.dart';
import 'package:mekaar_chat/core/theme/chat_preset_resolver.dart';
import 'package:mekaar_chat/core/widgets/mekaar_banner.dart';
import 'package:mekaar_chat/core/widgets/mekaar_bottom_nav.dart';
import 'package:mekaar_chat/core/widgets/mekaar_bottom_sheet.dart';
import 'package:mekaar_chat/core/widgets/mekaar_dialog.dart';
import 'package:mekaar_chat/core/widgets/mekaar_snackbar.dart';
import 'package:mekaar_chat/data/models/chat_theme_model.dart';
import 'package:mekaar_chat/data/models/sos_session_model.dart';
import 'package:mekaar_chat/data/repositories/auth_repository.dart';
import 'package:mekaar_chat/data/repositories/sos_repository.dart';
import 'package:mekaar_chat/features/auth/providers/auth_provider.dart';
import 'package:mekaar_chat/features/chat/providers/e2ee_room_status_provider.dart';
import 'package:mekaar_chat/features/chat/widgets/e2ee_security_chip.dart';
import 'package:mekaar_chat/features/guardian/widgets/guardian_sos_alert_banner.dart';
import 'package:mekaar_chat/features/sos/providers/sos_provider.dart';
import 'package:mekaar_chat/features/sos/widgets/emergency_active_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solar_icons/solar_icons.dart';

class _FakeAuthRepo extends Fake implements AuthRepository {
  @override
  Future<String> getUnlockMode() async => 'master';

  @override
  Future<bool> getDuressUnlockStatus() async => false;
}

class _FakeAuthNotifier extends AuthNotifier {
  _FakeAuthNotifier() : super(_FakeAuthRepo()) {
    state = AuthState(unlockMode: AuthUnlockMode.master);
  }
}

class _FakeSOSRepo extends Fake implements SOSRepository {
  final SOSSession? session;
  _FakeSOSRepo([this.session]);

  @override
  Future<SOSSession?> getActiveSOS() async => session;
}

class _FakeSOSNotifier extends SOSNotifier {
  _FakeSOSNotifier(SOSState initial) : super(_FakeSOSRepo(initial.activeSession)) {
    state = initial;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  group('T-P4-1 — Banner Darurat SOS Kontras WCAG AA & Target Sentuh', () {
    testWidgets('GuardianSOSAlertBanner merender subteks putih >= 4.5:1 di atas sosDeep', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeGuardedSessionsProvider.overrideWith(
              (ref) async => [
                {
                  'id': 'sos-sess-1',
                  'user_id': 'victim-1',
                  'user_name': 'Rani',
                  'message': 'Butuh pertolongan darurat sekarang',
                },
              ],
            ),
          ],
          child: MaterialApp(
            theme: MekaarTheme.lightTheme(),
            home: const Scaffold(
              body: GuardianSOSAlertBanner(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final banner = tester.widget<MekaarBanner>(find.byType(MekaarBanner));
      expect(banner.isSolid, isTrue);
      expect(banner.color, equals(MekaarColors.sosDeep));

      final subText = tester.widget<Text>(
        find.textContaining('Butuh pertolongan darurat sekarang'),
      );
      final ink = subText.style?.color;
      expect(ink, equals(Colors.white));
      final ratio = MekaarColors.contrastRatio(ink!, MekaarColors.sosDeep);
      expect(ratio, greaterThanOrEqualTo(4.5));
    });

    testWidgets('EmergencyActiveBanner memakai sosDeep solid, subteks putih >= 4.5:1, dan tombol >= 48x48dp', (
      tester,
    ) async {
      final session = SOSSession(
        id: 'sos-active-1',
        userId: 'user-1',
        status: 'active',
        startedAt: DateTime.parse('2026-12-11T02:00:00Z'),
        createdAt: DateTime.parse('2026-12-11T02:00:00Z'),
        gpsEnabled: true,
        micEnabled: true,
        videoEnabled: false,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => _FakeAuthNotifier()),
            sosProvider.overrideWith(
              (ref) => _FakeSOSNotifier(
                SOSState(
                  status: SOSStatus.active,
                  activeSession: session,
                  isGpsStreaming: true,
                  isAudioStreaming: true,
                  elapsedSeconds: 15,
                ),
              ),
            ),
          ],
          child: MaterialApp(
            theme: MekaarTheme.lightTheme(),
            home: const Scaffold(
              body: EmergencyActiveBanner(),
            ),
          ),
        ),
      );
      await tester.pump();

      final banner = tester.widget<MekaarBanner>(find.byType(MekaarBanner));
      expect(banner.isSolid, isTrue);
      expect(banner.color, equals(MekaarColors.sosDeep));

      final subTextFinder = find.textContaining('GPS Aktif');
      expect(subTextFinder, findsOneWidget);
      final subText = tester.widget<Text>(subTextFinder);
      expect(subText.style?.color, equals(Colors.white));
      expect(
        MekaarColors.contrastRatio(subText.style!.color!, MekaarColors.sosDeep),
        greaterThanOrEqualTo(4.5),
      );

      final bukaText = tester.widget<Text>(find.text('Buka'));
      final bukaSurface = MekaarColors.compositeOver(
        Colors.black.withValues(alpha: 0.22),
        MekaarColors.sosDeep,
      );
      expect(
        MekaarColors.contrastRatio(bukaText.style!.color!, bukaSurface),
        greaterThanOrEqualTo(4.5),
      );

      final akhiriText = tester.widget<Text>(find.text('Akhiri'));
      expect(
        MekaarColors.contrastRatio(akhiriText.style!.color!, Colors.white),
        greaterThanOrEqualTo(4.5),
      );

      final bukaSize = tester.getSize(
        find.ancestor(of: find.text('Buka'), matching: find.byType(InkWell)).first,
      );
      expect(bukaSize.width, greaterThanOrEqualTo(48.0));
      expect(bukaSize.height, greaterThanOrEqualTo(48.0));

      final akhiriSize = tester.getSize(
        find.ancestor(of: find.text('Akhiri'), matching: find.byType(InkWell)).first,
      );
      expect(akhiriSize.width, greaterThanOrEqualTo(48.0));
      expect(akhiriSize.height, greaterThanOrEqualTo(48.0));

      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pump();
        expect(
          find.bySemanticsLabel(RegExp('Buka layar darurat SOS')),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(RegExp('Akhiri mode darurat SOS')),
          findsOneWidget,
        );
      } finally {
        semanticsHandle.dispose();
      }
    });
  });

  group('T-P4-2 — Kontras Metadata, Tanda Baca, Header Tema & Bubble Sekunder', () {
    testWidgets('Matriks penuh ChatThemePreset x terang/gelap x isMe memenuhi WCAG AA numerik', (
      tester,
    ) async {
      final failures = <String>[];

      for (final isDark in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('p4_matrix_$isDark'),
            theme: isDark ? MekaarTheme.darkTheme() : MekaarTheme.lightTheme(),
            home: Builder(
              builder: (context) {
                final canvasBg = MekaarColors.backgroundOf(context);
                for (final preset in ChatThemePreset.values) {
                  final pref = ChatThemePreference(preset: preset);

                  // Header frosted theme spec check (light + dark)
                  final roomSpec = ChatPresetResolver.getRoomThemeSpec(pref, context);
                  final headerSurface = ChatPresetResolver.effectiveFrostedHeaderSurface(
                    roomSpec,
                    isDark: isDark,
                  );

                  final textRatio = MekaarColors.contrastRatioComposited(
                    roomSpec.textColor,
                    headerSurface,
                  );
                  if (textRatio < 4.5) {
                    failures.add(
                      'Header text $preset (${isDark ? 'dark' : 'light'}): ${textRatio.toStringAsFixed(2)}:1 < 4.5',
                    );
                  }

                  final subRatio = MekaarColors.contrastRatioComposited(
                    roomSpec.subtitleColor,
                    headerSurface,
                  );
                  if (subRatio < 4.5) {
                    failures.add(
                      'Header subtitle $preset (${isDark ? 'dark' : 'light'}): ${subRatio.toStringAsFixed(2)}:1 < 4.5',
                    );
                  }

                  final iconRatio = MekaarColors.contrastRatioComposited(
                    roomSpec.iconColor,
                    headerSurface,
                  );
                  if (iconRatio < 4.5) {
                    failures.add(
                      'Header icon $preset (${isDark ? 'dark' : 'light'}): ${iconRatio.toStringAsFixed(2)}:1 < 4.5',
                    );
                  }

                  // Bubble meta & read receipt checks across bg1, midpoint, bg2
                  for (final isMe in [true, false]) {
                    final spec = ChatPresetResolver.getBubbleSpec(pref, context, isMe: isMe);
                    Color raw1 = spec.backgroundColor;
                    Color raw2 = raw1;
                    final grad = spec.gradient;
                    if (grad is LinearGradient && grad.colors.isNotEmpty) {
                      raw1 = grad.colors.first;
                      raw2 = grad.colors.last;
                    }
                    final bg1 = MekaarColors.compositeOver(raw1, canvasBg);
                    final bg2 = MekaarColors.compositeOver(raw2, canvasBg);
                    final mid = Color.lerp(bg1, bg2, 0.5)!;

                    final metaInk = MekaarColors.metaInkFor(bg1, bg2);
                    for (final entry in [('start', bg1), ('mid', mid), ('end', bg2)]) {
                      final r = MekaarColors.contrastRatioComposited(metaInk, entry.$2);
                      if (r < 4.5) {
                        failures.add(
                          'metaInkFor $preset (${isDark ? 'dark' : 'light'}, isMe=$isMe, ${entry.$1}): ${r.toStringAsFixed(2)}:1 < 4.5',
                        );
                      }
                    }

                    final readInk = MekaarColors.readReceiptColorFor(bg1, bg2);
                    for (final entry in [('start', bg1), ('mid', mid), ('end', bg2)]) {
                      final r = MekaarColors.contrastRatioComposited(readInk, entry.$2);
                      if (r < 3.0) {
                        failures.add(
                          'readReceiptColorFor $preset (${isDark ? 'dark' : 'light'}, isMe=$isMe, ${entry.$1}): ${r.toStringAsFixed(2)}:1 < 3.0',
                        );
                      }
                    }
                  }
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        );
      }

      expect(failures, isEmpty, reason: failures.join('\n'));
    });

    test('readReceiptColorFor memenuhi >= 3.0:1 pada warna bermasalah (#136CFC, Oak #C6B287, Candy #F472B6-#FB7185)', () {
      const cases = <(Color, Color?)>[
        (Color(0xFF136CFC), null),
        (Color(0xFFC6B287), null),
        (Color(0xFFF472B6), Color(0xFFFB7185)),
      ];

      for (final pair in cases) {
        final c1 = pair.$1;
        final c2 = pair.$2 ?? pair.$1;
        final mid = Color.lerp(c1, c2, 0.5)!;
        final ink = MekaarColors.readReceiptColorFor(c1, pair.$2);

        expect(MekaarColors.contrastRatio(ink, c1), greaterThanOrEqualTo(3.0));
        expect(MekaarColors.contrastRatio(ink, mid), greaterThanOrEqualTo(3.0));
        expect(MekaarColors.contrastRatio(ink, c2), greaterThanOrEqualTo(3.0));
      }
    });

    test('MediaAlbumBubble memakai metaInkFor/readReceiptColorFor & FileBubbleCard memakai widget.textColor penuh', () {
      final mediaAlbumSrc = File('lib/core/widgets/bubbles/media_album_bubble.dart').readAsStringSync();
      expect(mediaAlbumSrc, contains('MekaarColors.metaInkFor(bg1, bg2)'));
      expect(mediaAlbumSrc, contains('MekaarColors.readReceiptColorFor(bg1, bg2)'));

      final fileCardSrc = File('lib/core/widgets/bubbles/file_bubble_card.dart').readAsStringSync();
      expect(fileCardSrc, isNot(contains('withValues(alpha: 0.65)')));
      expect(fileCardSrc, isNot(contains('withValues(alpha: 0.72)')));
    });
  });

  group('T-P4-3 — Custom Bubble Dead-Zone Lightness Guard & Alpha Hex Blending', () {
    testWidgets('Warna custom dead-zone (#FF7A7A, #FF8A00, #7C7C7C, #807A7A7A) mencapai >= 4.5:1 di light & dark', (
      tester,
    ) async {
      const testPairs = <(String, String?)>[
        ('FFFF7A7A', null),
        ('FFFF8A00', null),
        ('FF7C7C7C', null),
        ('807A7A7A', '80FF7A7A'),
        ('FFFF7A7A', 'FF38BDF8'),
      ];

      for (final isDark in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('p4_custom_$isDark'),
            theme: isDark ? MekaarTheme.darkTheme() : MekaarTheme.lightTheme(),
            home: Builder(
              builder: (context) {
                final canvasBg = MekaarColors.backgroundOf(context);
                for (final pair in testPairs) {
                  final pref = ChatThemePreference(
                    preset: ChatThemePreset.custom,
                    useCustomBubbleColors: true,
                    outgoingColor1: pair.$1,
                    outgoingColor2: pair.$2,
                    incomingColor1: pair.$1,
                    incomingColor2: pair.$2,
                  );

                  final roomSpec = ChatPresetResolver.getRoomThemeSpec(pref, context);
                  final headerSurface = ChatPresetResolver.effectiveFrostedHeaderSurface(
                    roomSpec,
                    isDark: isDark,
                  );
                  expect(
                    MekaarColors.contrastRatioComposited(roomSpec.iconColor, headerSurface),
                    greaterThanOrEqualTo(4.5),
                    reason: 'Custom iconColor gagal kontras untuk ${pair.$1}/${pair.$2} (${isDark ? 'dark' : 'light'})',
                  );

                  for (final isMe in [true, false]) {
                    final spec = ChatPresetResolver.getBubbleSpec(pref, context, isMe: isMe);
                    Color raw1 = spec.backgroundColor;
                    Color raw2 = raw1;
                    final grad = spec.gradient;
                    if (grad is LinearGradient && grad.colors.isNotEmpty) {
                      raw1 = grad.colors.first;
                      raw2 = grad.colors.last;
                    }
                    final bg1 = MekaarColors.compositeOver(raw1, canvasBg);
                    final bg2 = MekaarColors.compositeOver(raw2, canvasBg);
                    final mid = Color.lerp(bg1, bg2, 0.5)!;
                    final metaInk = MekaarColors.metaInkFor(bg1, bg2);

                    for (final stop in [bg1, mid, bg2]) {
                      expect(
                        MekaarColors.contrastRatioComposited(spec.textColor, stop),
                        greaterThanOrEqualTo(4.5),
                        reason: 'textColor gagal untuk ${pair.$1}/${pair.$2} isMe=$isMe (${isDark ? 'dark' : 'light'})',
                      );
                      expect(
                        MekaarColors.contrastRatioComposited(metaInk, stop),
                        greaterThanOrEqualTo(4.5),
                        reason: 'metaInk gagal untuk ${pair.$1}/${pair.$2} isMe=$isMe (${isDark ? 'dark' : 'light'})',
                      );
                    }
                  }
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        );
      }
    });
  });

  group('T-P4-4 — BottomNav, BottomSheet & Dialog Kontras dan Tata Kelola', () {
    testWidgets('MekaarBottomNav tinta aktif & nonaktif >= 4.5:1 di light & dark atas backdrop hitam & putih', (
      tester,
    ) async {
      for (final isDark in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('p4_nav_$isDark'),
            theme: isDark ? MekaarTheme.darkTheme() : MekaarTheme.lightTheme(),
            home: Builder(
              builder: (context) {
                final navTint = (isDark ? MekaarColors.cardDark : Colors.white)
                    .withValues(alpha: 0.96);
                final activeInk = MekaarColors.navActiveInkOf(context);
                final inactiveInk = MekaarColors.navInactiveInkOf(context);

                for (final backdrop in [Colors.black, Colors.white]) {
                  final composited = MekaarColors.compositeOver(navTint, backdrop);
                  expect(
                    MekaarColors.contrastRatio(activeInk, composited),
                    greaterThanOrEqualTo(4.5),
                  );
                  expect(
                    MekaarColors.contrastRatio(inactiveInk, composited),
                    greaterThanOrEqualTo(4.5),
                  );
                }

                return MekaarBottomNav(
                  currentIndex: 0,
                  onTap: (_) {},
                  items: const [
                    MekaarNavItem(
                      label: 'Pesan',
                      inactiveIcon: SolarIconsOutline.chatRoundDots,
                      activeIcon: SolarIconsBold.chatRoundDots,
                    ),
                    MekaarNavItem(
                      label: 'Peta',
                      inactiveIcon: SolarIconsOutline.mapPoint,
                      activeIcon: SolarIconsBold.mapPoint,
                    ),
                  ],
                );
              },
            ),
          ),
        );
        expect(find.byType(MekaarBottomNav), findsOneWidget);
      }
    });

    testWidgets('MekaarBottomSheet.show tanpa judul tetap merender tombol Tutup >= 48x48dp', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MekaarTheme.lightTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                return Center(
                  child: ElevatedButton(
                    onPressed: () {
                      MekaarBottomSheet.show<void>(
                        context: context,
                        showCloseButton: true,
                        builder: (_) => const Text('Konten sheet tanpa judul'),
                      );
                    },
                    child: const Text('Buka Sheet'),
                  ),
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('Buka Sheet'));
      await tester.pumpAndSettle();

      final closeFinder = find.byTooltip('Tutup');
      expect(closeFinder, findsOneWidget);
      final closeSize = tester.getSize(closeFinder);
      expect(closeSize.width, greaterThanOrEqualTo(48.0));
      expect(closeSize.height, greaterThanOrEqualTo(48.0));
    });

    test('Guardrail: showModalBottomSheet di lib/ hanya dipanggil oleh MekaarBottomSheet', () {
      final hits = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final src = entity.readAsStringSync();
        if (src.contains('showModalBottomSheet')) {
          hits.add(entity.path.replaceAll('\\', '/'));
        }
      }
      expect(hits, equals(['lib/core/widgets/mekaar_bottom_sheet.dart']));
    });

    testWidgets('MekaarDialog ikon semantik >= 3.0:1 & resolveSafeConfirmColor menolak warna rendah kontras', (
      tester,
    ) async {
      for (final isDark in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('p4_dialog_$isDark'),
            theme: isDark ? MekaarTheme.darkTheme() : MekaarTheme.lightTheme(),
            home: Builder(
              builder: (context) {
                final dialogSurface = isDark ? MekaarColors.cardDark : Colors.white;
                expect(
                  MekaarColors.contrastRatio(MekaarColors.safeTextOf(context), dialogSurface),
                  greaterThanOrEqualTo(3.0),
                );
                expect(
                  MekaarColors.contrastRatio(MekaarColors.errorTextOf(context), dialogSurface),
                  greaterThanOrEqualTo(3.0),
                );
                expect(
                  MekaarColors.contrastRatio(MekaarColors.accentTextOf(context), dialogSurface),
                  greaterThanOrEqualTo(3.0),
                );

                // Override rendah kontras terhadap surface dialog (kuning neon di terang / slate gelap di gelap)
                final surface = Theme.of(context).colorScheme.surface;
                final lowContrastOverride =
                    isDark ? const Color(0xFF1E293B) : const Color(0xFFFEF08A);
                final resolved = MekaarDialog.resolveSafeConfirmColor(
                  context,
                  confirmColor: lowContrastOverride,
                  isDestructive: false,
                );
                expect(
                  MekaarColors.contrastRatio(lowContrastOverride, surface),
                  lessThan(4.5),
                );
                expect(
                  MekaarColors.contrastRatio(resolved, surface),
                  greaterThanOrEqualTo(4.5),
                );

                return const SizedBox.shrink();
              },
            ),
          ),
        );
      }
    });
  });

  group('T-P4-5 — E2eeSecurityChip & MekaarSnackbar Kontras dan Live Region', () {
    testWidgets('E2eeSecurityChip semua status >= 4.5:1, tombol >= 48x48dp, liveRegion, & tidak auto-hilang 1.5s', (
      tester,
    ) async {
      for (final isDark in [false, true]) {
        for (final status in E2eeRoomStatus.values) {
          var tappedAction = false;
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('p4_chip_${isDark}_${status.name}'),
              theme: isDark ? MekaarTheme.darkTheme() : MekaarTheme.lightTheme(),
              home: Scaffold(
                body: Center(
                  child: E2eeSecurityChip(
                    status: status,
                    onRetry: () => tappedAction = true,
                    onRestore: () => tappedAction = true,
                  ),
                ),
              ),
            ),
          );

          // Pastikan tidak auto-dismiss saat 2 detik berlalu (default autoDismissDelay == null)
          await tester.pump(const Duration(seconds: 2));
          expect(find.byType(E2eeSecurityChip), findsOneWidget);

          final chipContext = tester.element(find.byType(E2eeSecurityChip));
          final containerBg = isDark ? MekaarColors.cardDark : Colors.white;
          final chipInk = switch (status) {
            E2eeRoomStatus.preparing || E2eeRoomStatus.negotiating =>
              MekaarColors.accentTextOf(chipContext),
            E2eeRoomStatus.peerMissingKey || E2eeRoomStatus.groupServerEncrypted =>
              MekaarColors.warnTextOf(chipContext),
            E2eeRoomStatus.needsRestore => MekaarColors.errorTextOf(chipContext),
            E2eeRoomStatus.ready || E2eeRoomStatus.groupE2eeReady =>
              MekaarColors.safeTextOf(chipContext),
          };

          expect(
            MekaarColors.contrastRatio(chipInk, containerBg),
            greaterThanOrEqualTo(4.5),
            reason: 'Status $status (${isDark ? 'dark' : 'light'}) vs chip surface gagal 4.5:1',
          );

          final liveRegionFinder = find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          );
          expect(liveRegionFinder, findsWidgets);

          if (status == E2eeRoomStatus.peerMissingKey || status == E2eeRoomStatus.needsRestore) {
            final actionLabel = status == E2eeRoomStatus.peerMissingKey ? 'Coba Lagi' : 'Pulihkan';
            final actionInkWell = find.ancestor(
              of: find.text(actionLabel),
              matching: find.byType(InkWell),
            ).first;
            expect(actionInkWell, findsOneWidget);
            final size = tester.getSize(actionInkWell);
            expect(size.width, greaterThanOrEqualTo(48.0));
            expect(size.height, greaterThanOrEqualTo(48.0));
            await tester.tap(actionInkWell);
            expect(tappedAction, isTrue);
          }
        }
      }
    });

    testWidgets('MekaarSnackbar 4 varian semantik >= 3.0:1 di light & dark dan membungkus liveRegion', (
      tester,
    ) async {
      for (final isDark in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('p4_snack_$isDark'),
            theme: isDark ? MekaarTheme.darkTheme() : MekaarTheme.lightTheme(),
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  final pillBg = MekaarColors.surfaceOf(context);
                  expect(
                    MekaarColors.contrastRatio(MekaarColors.safeTextOf(context), pillBg),
                    greaterThanOrEqualTo(3.0),
                  );
                  expect(
                    MekaarColors.contrastRatio(MekaarColors.accentTextOf(context), pillBg),
                    greaterThanOrEqualTo(3.0),
                  );
                  expect(
                    MekaarColors.contrastRatio(MekaarColors.errorTextOf(context), pillBg),
                    greaterThanOrEqualTo(3.0),
                  );
                  expect(
                    MekaarColors.contrastRatio(MekaarColors.warnTextOf(context), pillBg),
                    greaterThanOrEqualTo(3.0),
                  );

                  return ElevatedButton(
                    onPressed: () => MekaarSnackbar.warning(context, 'Peringatan kontras'),
                    child: const Text('Show Warning'),
                  );
                },
              ),
            ),
          ),
        );

        await tester.tap(find.text('Show Warning'));
        await tester.pump();

        expect(find.text('Peringatan kontras'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
          findsWidgets,
        );
      }
    });
  });
}
