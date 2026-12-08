import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/core/constants/comic_theme_tokens.dart';
import 'package:mekaar_chat/core/constants/motion.dart';
import 'package:mekaar_chat/core/constants/typography.dart';
import 'package:mekaar_chat/core/theme/chat_preset_resolver.dart';
import 'package:mekaar_chat/core/widgets/comic_theme_widgets.dart';
import 'package:mekaar_chat/data/models/chat_theme_model.dart';

void main() {
  group('Tema Comic v2 Phase 1 — Tokens, Resolver & Reusable Widgets', () {
    testWidgets(
      'getBubbleSpec mengembalikan palet Light & Dark Comic v2 yang presisi',
      (tester) async {
        for (final isDark in [false, true]) {
          final palette = MekaarComicPalette.fromBrightness(isDark: isDark);
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('bubble_$isDark'),
              theme: isDark ? ThemeData.dark() : ThemeData.light(),
              home: Builder(
                builder: (context) {
                  final outgoing = ChatPresetResolver.getBubbleSpec(
                    ChatThemePreference.comic,
                    context,
                    isMe: true,
                  );
                  expect(outgoing.backgroundColor, equals(palette.outgoingBg));
                  expect(outgoing.textColor, equals(palette.outgoingText));
                  expect(
                    outgoing.border!.top.color,
                    equals(palette.outgoingBorder),
                  );
                  expect(
                    outgoing.border!.top.width,
                    equals(MekaarComicMetrics.borderWidth),
                  );
                  expect(
                    outgoing.boxShadow!.first.color,
                    equals(palette.hardShadow),
                  );
                  expect(
                    outgoing.boxShadow!.first.offset,
                    equals(MekaarComicMetrics.shadowOffset),
                  );
                  expect(outgoing.boxShadow!.first.blurRadius, equals(0));

                  final incoming = ChatPresetResolver.getBubbleSpec(
                    ChatThemePreference.comic,
                    context,
                    isMe: false,
                  );
                  expect(incoming.backgroundColor, equals(palette.incomingBg));
                  expect(incoming.textColor, equals(palette.incomingText));
                  expect(
                    incoming.border!.top.color,
                    equals(palette.incomingBorder),
                  );
                  expect(
                    incoming.border!.top.width,
                    equals(MekaarComicMetrics.borderWidth),
                  );
                  expect(
                    incoming.boxShadow!.first.offset,
                    equals(MekaarComicMetrics.shadowOffset),
                  );
                  return const SizedBox();
                },
              ),
            ),
          );
        }
      },
    );

    testWidgets(
      'ChatRoomThemeSpec.isComic bernilai true hanya untuk varian Comic dan false untuk 6 preset lain',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(),
            home: Builder(
              builder: (context) {
                for (final comicPref in const [
                  ChatThemePreference(preset: ChatThemePreset.comic),
                  ChatThemePreference(preset: ChatThemePreset.comicPopArt),
                  ChatThemePreference(preset: ChatThemePreset.diary),
                ]) {
                  final spec = ChatPresetResolver.getRoomThemeSpec(
                    comicPref,
                    context,
                  );
                  expect(spec.isComic, isTrue);
                }

                for (final otherPref in const [
                  ChatThemePreference.mekaar,
                  ChatThemePreference.neuro,
                  ChatThemePreference.mecha,
                  ChatThemePreference.pixel,
                  ChatThemePreference.candy,
                  ChatThemePreference.eco,
                ]) {
                  final spec = ChatPresetResolver.getRoomThemeSpec(
                    otherPref,
                    context,
                  );
                  expect(
                    spec.isComic,
                    isFalse,
                    reason: '${otherPref.preset} seharusnya bukan isComic',
                  );
                }

                return const SizedBox();
              },
            ),
          ),
        );
      },
    );

    test('nameplateColorsFor menghasilkan warna deterministik per senderKey', () {
      final first = MekaarComicPalette.nameplateColorsFor(
        'user-alpha',
        isDark: false,
      );
      final second = MekaarComicPalette.nameplateColorsFor(
        'user-alpha',
        isDark: false,
      );
      final darkVariant = MekaarComicPalette.nameplateColorsFor(
        'user-alpha',
        isDark: true,
      );

      expect(first.bg, equals(second.bg));
      expect(first.text, equals(second.text));
      expect(darkVariant.bg, isA<Color>());
    });

    test('Token starburst Light & Dark tidak memakai latar kuning agar emoji kuning kontras', () {
      const yellowHex = Color(0xFFFFD23F);
      expect(MekaarComicPalette.light.starburstFill, equals(const Color(0xFFFFFFFF)));
      expect(MekaarComicPalette.light.starburstBorder, equals(const Color(0xFF111111)));
      expect(MekaarComicPalette.light.starburstText, equals(const Color(0xFF111111)));
      expect(MekaarComicPalette.light.starburstFill, isNot(equals(yellowHex)));

      expect(MekaarComicPalette.dark.starburstFill, equals(const Color(0xFF2B1D3D)));
      expect(MekaarComicPalette.dark.starburstBorder, equals(const Color(0xFFFFD23F)));
      expect(MekaarComicPalette.dark.starburstText, equals(const Color(0xFFFFF3D1)));
      expect(MekaarComicPalette.dark.starburstFill, isNot(equals(yellowHex)));
    });

    test('MekaarTypography.comicDisplay memakai aset lokal Baloo2', () {
      final style = MekaarTypography.comicDisplay(color: Colors.black);
      expect(style.fontFamily, equals(MekaarTypography.brandFontFamily));
      expect(
        style.fontFamilyFallback,
        equals(MekaarTypography.brandFontFallbacks),
      );
      expect(style.fontWeight, equals(FontWeight.w800));
    });

    testWidgets(
      'Wallpaper comicHalftone dan 6 widget reusable Comic v2 merender bersih di Light & Dark',
      (tester) async {
        for (final isDark in [false, true]) {
          var burstTapped = false;
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('widgets_$isDark'),
              theme: isDark ? ThemeData.dark() : ThemeData.light(),
              home: Scaffold(
                body: Stack(
                  children: [
                    Builder(
                      builder: (context) => ChatPresetResolver.buildWallpaper(
                        ChatThemePreference.comic,
                        context,
                      ),
                    ),
                    SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const ComicNarrationBox(text: 'Hari Ini'),
                          const SizedBox(height: 8),
                          const ComicNarrationBox(
                            text: 'Terenkripsi ujung-ke-ujung',
                            isSystemVariant: true,
                            leading: Icon(Icons.lock, size: 14),
                          ),
                          const SizedBox(height: 8),
                          const ComicPortraitFrame(initial: 'R'),
                          const SizedBox(height: 8),
                          const ComicNameplate(
                            senderName: 'Rina',
                            senderKey: 'rina-01',
                          ),
                          const SizedBox(height: 8),
                          const ComicFlashbackQuote(
                            senderName: 'Budi',
                            previewText: 'Kita berangkat jam 7 ya',
                          ),
                          const SizedBox(height: 8),
                          ComicStarburstBadge(
                            emoji: '🔥',
                            count: 3,
                            onTap: () => burstTapped = true,
                          ),
                          const SizedBox(height: 12),
                          const ComicThoughtCloud(
                            child: Text('...'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );

          await tester.pump(MekaarMotion.pop);

          expect(find.byType(ComicNarrationBox), findsNWidgets(2));
          expect(find.byType(ComicPortraitFrame), findsOneWidget);
          expect(find.byType(ComicNameplate), findsOneWidget);
          expect(find.byType(ComicFlashbackQuote), findsOneWidget);
          expect(find.byType(ComicStarburstBadge), findsOneWidget);
          expect(find.byType(ComicThoughtCloud), findsOneWidget);
          expect(find.text('HARI INI'), findsOneWidget);
          expect(find.text('RINA'), findsOneWidget);
          expect(find.text('KILAS BALIK'), findsOneWidget);
          expect(tester.takeException(), isNull);

          await tester.tap(find.byType(ComicStarburstBadge));
          await tester.pump();
          expect(burstTapped, isTrue);
        }
      },
    );
  });
}
