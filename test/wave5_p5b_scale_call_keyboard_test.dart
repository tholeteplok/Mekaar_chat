import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mekaar_chat/core/constants/colors.dart';
import 'package:mekaar_chat/core/constants/themes.dart';
import 'package:mekaar_chat/data/models/chat_theme_model.dart';
import 'package:mekaar_chat/core/theme/chat_preset_resolver.dart';
import 'package:mekaar_chat/core/widgets/animations.dart';
import 'package:mekaar_chat/core/widgets/custom_app_bar.dart';
import 'package:mekaar_chat/core/widgets/mekaar_scaffold.dart';
import 'package:mekaar_chat/core/widgets/mekaar_sliding_segment_bar.dart';
import 'package:mekaar_chat/core/widgets/mekaar_tab_header.dart';
import 'package:mekaar_chat/core/widgets/mekaar_top_bar.dart';
import 'package:mekaar_chat/core/widgets/scroll_to_bottom_button.dart';
import 'package:mekaar_chat/features/chat/providers/e2ee_room_status_provider.dart';
import 'package:mekaar_chat/features/chat/screens/call_screen.dart';
import 'package:mekaar_chat/features/chat/widgets/chat_composer.dart';
import 'package:mekaar_chat/features/chat/widgets/e2ee_security_chip.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wave4b2_screen_accessibility_test.dart' as wave4b2;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('T-P5-3 — Skala Teks 2.0x Tanpa Clipping atau RenderFlex Overflow', () {
    testWidgets('MekaarTopBar di MekaarScaffold menskalakan tinggi tanpa clamp 1.15 pada 2.0x', (
      tester,
    ) async {
      final topBarSrc = File('lib/core/widgets/mekaar_top_bar.dart').readAsStringSync();
      expect(topBarSrc.contains('maxScaleFactor: 1.15'), isFalse);

      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const bar = MekaarTopBar(
        title: 'Pengaturan Keamanan & Privasi Lanjutan',
        subtitle: 'Kelola kunci enkripsi, PIN samaran, dan log perangkat Anda',
        showBackButton: true,
      );

      late double scaledPreferredHeight;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: MekaarTheme.lightTheme(),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 800),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Builder(
                builder: (ctx) {
                  scaledPreferredHeight = bar.preferredSizeFor(ctx).height;
                  return MekaarScaffold(
                    appBar: bar,
                    body: const Center(child: Text('Konten Utama')),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(scaledPreferredHeight, greaterThan(136.0));
      final renderedSize = tester.getSize(find.byType(MekaarTopBar));
      expect(renderedSize.height, greaterThan(136.0));
      expect(renderedSize.height, lessThanOrEqualTo(scaledPreferredHeight));
    });

    testWidgets('CustomAppBar (standard, floating, materialHeader) aman pada skala teks 2.0x', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final mode in ['standard', 'floating', 'material']) {
        final bar = CustomAppBar(
          title: 'Kontak Darurat Terpercaya Sekali',
          subtitle: 'Online - Terenkripsi End-to-End',
          avatarInitial: 'K',
          showOnlineIndicator: true,
          isOnline: true,
          isFloating: mode == 'floating',
          isMaterialHeader: mode == 'material',
          onAvatarTap: () {},
        );

        late double scaledHeight;
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: MekaarTheme.lightTheme(),
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(360, 800),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: Builder(
                  builder: (ctx) {
                    scaledHeight = bar.preferredSizeFor(ctx).height;
                    return MekaarScaffold(
                      appBar: bar,
                      body: const SizedBox.expand(),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.takeException(),
          isNull,
          reason: 'Mode CustomAppBar "$mode" gagal/overflow pada textScale 2.0x',
        );
        expect(
          scaledHeight,
          greaterThan(mode == 'floating' ? (kToolbarHeight + 20.0) : kToolbarHeight),
        );
      }
    });

    testWidgets('E2eeSecurityChip needsRestore & ChatComposer tidak overflow pada skala teks 2.0x', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: MekaarTheme.lightTheme(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2.0),
            ),
            child: Scaffold(
              body: Center(
                child: E2eeSecurityChip(
                  status: E2eeRoomStatus.needsRestore,
                  onRestore: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final controller = TextEditingController(
        text: 'Baris 1\nBaris 2\nBaris 3\nBaris 4\nBaris 5',
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: MekaarTheme.lightTheme(),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 800),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: ChatComposer(
                    chatId: 'room-scale-2x',
                    controller: controller,
                    replyMessage: null,
                    onSend: () {},
                    onCancelReply: () {},
                    roomThemeSpec: const ChatRoomThemeSpec(
                      preset: ChatThemePreset.mekaar,
                      primaryAccentColor: MekaarColors.blue,
                      secondaryAccentColor: MekaarColors.darkBlue,
                      iconColor: MekaarColors.blue,
                      textColor: MekaarColors.textPrimaryLight,
                      subtitleColor: MekaarColors.textSecondaryLight,
                    ),
                    e2eeStatus: E2eeRoomStatus.needsRestore,
                    onRestoreE2ee: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('T-P5-3 — Aksesibilitas CallScreen (Kontrol Pembaca Layar, LiveRegion, Kontras, 2.0x)', () {
    test('resolveCallControlsVisibility menjaga kontrol selalu terlihat saat accessibleNavigation aktif', () {
      expect(
        resolveCallControlsVisibility(
          canHideControls: true,
          controlsVisible: false,
          accessibleNavigation: true,
        ),
        isTrue,
      );
      expect(
        resolveCallControlsVisibility(
          canHideControls: true,
          controlsVisible: false,
          accessibleNavigation: false,
        ),
        isFalse,
      );
      expect(
        resolveCallControlsVisibility(
          canHideControls: false,
          controlsVisible: false,
          accessibleNavigation: false,
        ),
        isTrue,
      );
    });

    test('CallScreen memakai 1 liveRegion status panggilan, restore keyboard/semantics, & kontras error >= 4.5:1', () {
      final callSrc = File('lib/features/chat/screens/call_screen.dart').readAsStringSync();

      // Hanya 1 liveRegion utama untuk status panggilan (bukan 2 yang memicu pengumuman ganda)
      expect(callSrc, contains("key: const ValueKey('call_status_live_region')"));
      final liveRegionCount = RegExp(r'liveRegion\s*:\s*true').allMatches(callSrc).length;
      // 1 untuk call_status_live_region + 1 untuk CallRemoteMutedChip yang terpisah
      expect(liveRegionCount, equals(2));

      // Kontrak kontrol error tidak lagi memakai sosRed low-contrast di atas latar gelap CallScreen
      expect(callSrc.contains('MekaarColors.sosRed'), isFalse);
      expect(callSrc, contains('MekaarColors.errorDarkInk'));
      expect(callSrc, contains('MekaarColors.sosDeep'));
      expect(callSrc, contains('Tampilkan kontrol panggilan'));
      expect(callSrc, contains('Expanded(\n                            child: _controlButton('));

      expect(
        MekaarColors.contrastRatio(MekaarColors.errorDarkInk, Colors.black),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        MekaarColors.contrastRatio(
          MekaarColors.errorDarkInk,
          MekaarColors.stealthCard,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        MekaarColors.contrastRatio(MekaarColors.sosDeep, Colors.white),
        greaterThanOrEqualTo(4.5),
      );
    });

    testWidgets('Pola tombol kontrol CallScreen (Expanded x 4) & teks IncomingCall aman pada 2.0x', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: MekaarTheme.darkTheme(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(2.0),
            ),
            child: Scaffold(
              backgroundColor: Colors.black,
              body: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text(
                    'Panggilan Video Masuk...',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: const [
                      Expanded(
                        child: Text(
                          'Speaker',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          'Kamera Mati',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          'Mikrofon',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          'Akhiri',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('T-P5-3 — Fokus Keyboard (Tab, Enter, Space) & Audit GestureDetector', () {
    testWidgets('PressableScale(onLongPress:) tanpa onTap dapat difokus Tab, menampilkan ring, & aktif via Enter/Space', (
      tester,
    ) async {
      var longPressCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: MekaarTheme.lightTheme(),
          home: Scaffold(
            body: Center(
              child: PressableScale(
                onLongPress: () => longPressCount++,
                child: const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Tekan Lama'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      final focusDecorations = tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .where((d) {
            final dec = d.decoration;
            return dec is BoxDecoration && dec.border != null;
          });
      expect(focusDecorations, isNotEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(longPressCount, equals(2));
    });

    testWidgets('MekaarSlidingSegmentBar, ScrollToBottomButton, & MekaarTabHeader mendukung navigasi Tab & Enter/Space', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        var selectedTab = 0;
        var scrolledCount = 0;
        var searchClosedCount = 0;
        final searchController = TextEditingController(text: 'Budi');
        addTearDown(searchController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: MekaarTheme.lightTheme(),
            home: StatefulBuilder(
              builder: (context, setState) {
                return Scaffold(
                  body: Column(
                    children: [
                      MekaarTabHeader(
                        title: 'Obrolan',
                        isSearchActive: true,
                        searchController: searchController,
                        onSearchChanged: (_) => setState(() {}),
                        onSearchClosed: () => searchClosedCount++,
                      ),
                      MekaarSlidingSegmentBar(
                        tabs: const ['Semua', 'Grup'],
                        selectedIndex: selectedTab,
                        onTabSelected: (idx) => setState(() => selectedTab = idx),
                      ),
                      ScrollToBottomButton(
                        visible: true,
                        onTap: () => scrolledCount++,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Hit target tombol clear & Batal pada MekaarTabHeader >= 48dp
        expect(
          tester.getSize(find.bySemanticsLabel('Hapus kata kunci pencarian')).height,
          greaterThanOrEqualTo(48),
        );
        expect(
          tester.getSize(find.bySemanticsLabel('Tutup pencarian')).height,
          greaterThanOrEqualTo(48),
        );

        // Traversal Tab dari TextField -> Hapus -> Batal -> Tab 0 -> Tab 1 -> ScrollToBottom
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(searchController.text, isEmpty);

        // Setelah teks kosong, tombol Hapus non-fokus; Tab berikutnya mendarat ke Batal -> Tutup pencarian
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(searchClosedCount, equals(1));

        // Tab ke segment "Semua", lalu ke segment "Grup", lalu aktifkan via Space
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(selectedTab, equals(1));

        // Tab ke ScrollToBottomButton, lalu aktifkan via Enter
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(scrolledCount, equals(1));
      } finally {
        handle.dispose();
      }
    });

    test('docs/GESTURE_DETECTOR_ACCESSIBILITY_AUDIT.md cocok 100% dengan seluruh GestureDetector di lib/', () {
      final actualCounts = <String, int>{};
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final count = 'GestureDetector('.allMatches(entity.readAsStringSync()).length;
        if (count > 0) {
          actualCounts[entity.path.replaceAll('\\', '/')] = count;
        }
      }

      final docFile = File('docs/GESTURE_DETECTOR_ACCESSIBILITY_AUDIT.md');
      expect(docFile.existsSync(), isTrue);

      final docCounts = <String, int>{};
      final rowRegex = RegExp(r'^\|\s*`(lib/[^`]+)`\s*\|\s*(\d+)\s*\|');
      for (final line in docFile.readAsLinesSync()) {
        final m = rowRegex.firstMatch(line);
        if (m != null) {
          final path = m.group(1)!;
          docCounts[path] = (docCounts[path] ?? 0) + 1;
        }
      }

      expect(
        docCounts,
        equals(actualCounts),
        reason:
            'Jumlah & daftar file GestureDetector di docs/GESTURE_DETECTOR_ACCESSIBILITY_AUDIT.md '
            'harus selalu sinkron dengan direktori lib/.',
      );
    });
  });

  group('T-P5-4 — Kejujuran Guardrail Leksikal IconButton Tooltip', () {
    test('Seluruh repo lib/ lolos scanner leksikal tanpa IconButton tanpa tooltip', () {
      expect(wave4b2.findIconButtonsWithoutTooltipInRepo(), isEmpty);
    });

    test('Counter-example: komentar & string literal "tooltip:" tidak boleh mengecoh scanner (WAJIB GAGAL)', () {
      const bogusLineCommentAndString = '''
Widget build(BuildContext context) {
  return IconButton(
    // tooltip: 'Komentar palsu'
    icon: const Icon(Icons.add),
    onPressed: () => debugPrint('tooltip: string palsu'),
  );
}
''';
      expect(
        wave4b2.findIconButtonsWithoutTooltipInSource(bogusLineCommentAndString),
        equals(['<memory>:2']),
      );

      const bogusBlockCommentAndMultiline = """
Widget build(BuildContext context) {
  const hint = '''tooltip: multiline palsu''';
  const rawHint = r"tooltip: raw string palsu";
  return IconButton.outlined(
    /* /* nested comment tooltip: 'palsu' */ tooltip: 'luar' */
    icon: Icon(Icons.close, semanticLabel: '\${hint + rawHint}'),
    onPressed: () {},
  );
}
""";
      expect(
        wave4b2.findIconButtonsWithoutTooltipInSource(bogusBlockCommentAndMultiline),
        equals(['<memory>:4']),
      );

      const nestedChildTooltipOnly = '''
Widget build(BuildContext context) {
  return IconButton(
    icon: Tooltip(message: 'Anak saja', child: Icon(Icons.info)),
    onPressed: () {},
  );
}
''';
      expect(
        wave4b2.findIconButtonsWithoutTooltipInSource(nestedChildTooltipOnly),
        equals(['<memory>:2']),
      );
    });

    test('Valid case: tanda ) di dalam string/komentar sebelum tooltip asli tetap LOLOS, dan styleFrom diabaikan', () {
      const validWithParenInString = '''
Widget build(BuildContext context) {
  return Column(
    children: [
      IconButton(
        onPressed: () => debugPrint('close ) safely /* ) */'),
        style: IconButton.styleFrom(backgroundColor: Colors.red),
        icon: const Icon(Icons.close /* ) */),
        tooltip: 'Tutup dialog',
      ),
      IconButton.filledTonal(
        icon: const Icon(Icons.check),
        onPressed: () {},
        tooltip: 'Simpan',
      ),
    ],
  );
}
''';
      expect(
        wave4b2.findIconButtonsWithoutTooltipInSource(validWithParenInString),
        isEmpty,
      );
    });
  });
}
