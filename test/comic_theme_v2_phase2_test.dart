import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mekaar_chat/core/constants/motion.dart';
import 'package:mekaar_chat/core/widgets/chat_bubble.dart';
import 'package:mekaar_chat/core/widgets/chat_date_separator.dart';
import 'package:mekaar_chat/core/widgets/comic_theme_widgets.dart';
import 'package:mekaar_chat/data/models/chat_theme_model.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/features/chat/widgets/typing_indicator.dart';

void main() {
  group('Tema Comic v2 Phase 2 — T3, T5, T6 Wiring', () {
    testWidgets(
      'ChatDateSeparator merender ComicNarrationBox saat isComic true dan pill standar saat false',
      (tester) async {
        final today = DateTime.now();

        for (final isDark in [false, true]) {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('date_comic_$isDark'),
              theme: isDark ? ThemeData.dark() : ThemeData.light(),
              home: Scaffold(
                body: ChatDateSeparator(date: today, isComic: true),
              ),
            ),
          );

          expect(find.byType(ComicNarrationBox), findsOneWidget);
          expect(find.text('HARI INI'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('date_default'),
            theme: ThemeData.light(),
            home: Scaffold(
              body: ChatDateSeparator(date: today, isComic: false),
            ),
          ),
        );

        expect(find.byType(ComicNarrationBox), findsNothing);
        expect(find.text('Hari ini'), findsOneWidget);
      },
    );

    testWidgets(
      'ChatBubble MessageType.system memakai ComicNarrationBox pada tema Comic dan pill biasa pada Mekaar Core',
      (tester) async {
        final systemMsg = Message(
          id: 'sys-1',
          roomId: 'room-1',
          senderId: 'system',
          content: 'Pesan terenkripsi ujung-ke-ujung',
          type: MessageType.system,
          createdAt: DateTime.parse('2026-12-08T10:00:00Z'),
          updatedAt: DateTime.parse('2026-12-08T10:00:00Z'),
        );

        SharedPreferences.setMockInitialValues({
          'mekaar_chat_theme_pref': jsonEncode(ChatThemePreference.comic.toJson()),
        });

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('sys_comic_scope'),
            child: MaterialApp(
              theme: ThemeData.light(),
              home: Scaffold(
                body: ChatBubble(message: systemMsg, isMe: false),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(ComicNarrationBox), findsOneWidget);
        expect(find.text('PESAN TERENKRIPSI UJUNG-KE-UJUNG'), findsOneWidget);
        expect(tester.takeException(), isNull);

        SharedPreferences.setMockInitialValues({
          'mekaar_chat_theme_pref': jsonEncode(ChatThemePreference.mekaar.toJson()),
        });

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('sys_mekaar_scope'),
            child: MaterialApp(
              theme: ThemeData.light(),
              home: Scaffold(
                body: ChatBubble(message: systemMsg, isMe: false),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(ComicNarrationBox), findsNothing);
        expect(find.text('Pesan terenkripsi ujung-ke-ujung'), findsOneWidget);
      },
    );

    testWidgets(
      'ReactionsStrip merender ComicStarburstBadge saat isComic true dan pill standar saat false',
      (tester) async {
        String? reactedEmoji;

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('react_comic'),
            theme: ThemeData.light(),
            home: Scaffold(
              body: ReactionsStrip(
                reactions: const {
                  '🔥': ['u1', 'u2'],
                },
                isMe: false,
                isComic: true,
                onReact: (emoji) => reactedEmoji = emoji,
              ),
            ),
          ),
        );
        await tester.pump(MekaarMotion.pop);

        expect(find.byType(ComicStarburstBadge), findsOneWidget);
        await tester.tap(find.byType(ComicStarburstBadge));
        await tester.pump();
        expect(reactedEmoji, equals('🔥'));

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('react_default'),
            theme: ThemeData.light(),
            home: Scaffold(
              body: ReactionsStrip(
                reactions: const {
                  '🔥': ['u1', 'u2'],
                },
                isMe: false,
                isComic: false,
              ),
            ),
          ),
        );
        await tester.pump(MekaarMotion.pop);

        expect(find.byType(ComicStarburstBadge), findsNothing);
        expect(find.text('🔥 2'), findsOneWidget);
      },
    );

    testWidgets(
      'TypingIndicator membungkus titik memantul dalam ComicThoughtCloud saat isComic true',
      (tester) async {
        for (final isDark in [false, true]) {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('typing_comic_$isDark'),
              theme: isDark ? ThemeData.dark() : ThemeData.light(),
              home: const Scaffold(
                body: TypingIndicator(isComic: true),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(find.byType(ComicThoughtCloud), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey('typing_default'),
            home: Scaffold(
              body: TypingIndicator(isComic: false),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.byType(ComicThoughtCloud), findsNothing);
      },
    );
  });
}
