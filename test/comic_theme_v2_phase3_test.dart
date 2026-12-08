import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mekaar_chat/core/constants/comic_theme_tokens.dart';
import 'package:mekaar_chat/core/constants/icons.dart';
import 'package:mekaar_chat/core/widgets/chat_bubble.dart';
import 'package:mekaar_chat/core/widgets/comic_theme_widgets.dart';
import 'package:mekaar_chat/data/models/chat_theme_model.dart';
import 'package:mekaar_chat/data/models/message_model.dart';

void main() {
  group('Tema Comic v2 Phase 3 — T4, T7, T9 & ReadReceiptIcon', () {
    final ts = DateTime.parse('2026-12-08T10:00:00Z');

    Message buildMessage({
      required String id,
      String senderId = 'sender-1',
      String content = 'Halo dunia komik!',
      String? replyToId,
      MessageType type = MessageType.text,
    }) {
      return Message(
        id: id,
        roomId: 'room-1',
        senderId: senderId,
        content: content,
        replyToId: replyToId,
        type: type,
        createdAt: ts,
        updatedAt: ts,
      );
    }

    testWidgets(
      'T4: ChatBubble dengan reply merender ComicFlashbackQuote di tema Comic dan memicu onReplyTap',
      (tester) async {
        final target = buildMessage(
          id: 'msg-origin',
          senderId: 'u-budi',
          content: 'Jangan lupa bawa jas hujan ya',
        );
        final reply = buildMessage(
          id: 'msg-reply',
          senderId: 'u-rina',
          content: 'Siap kapten!',
          replyToId: 'msg-origin',
        );
        String? jumpedId;

        SharedPreferences.setMockInitialValues({
          'mekaar_chat_theme_pref': jsonEncode(ChatThemePreference.comic.toJson()),
        });

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('reply_comic_scope'),
            child: MaterialApp(
              theme: ThemeData.light(),
              home: Scaffold(
                body: ChatBubble(
                  message: reply,
                  isMe: true,
                  replyToMessage: target,
                  replyToSenderName: 'Budi',
                  onReplyTap: (id) => jumpedId = id,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(ComicFlashbackQuote), findsOneWidget);
        expect(find.text('KILAS BALIK'), findsOneWidget);
        expect(find.text('Budi'), findsOneWidget);
        expect(find.text('Jangan lupa bawa jas hujan ya'), findsOneWidget);

        await tester.tap(find.byType(ComicFlashbackQuote));
        await tester.pump();
        expect(jumpedId, equals('msg-origin'));
        expect(tester.takeException(), isNull);

        SharedPreferences.setMockInitialValues({
          'mekaar_chat_theme_pref': jsonEncode(ChatThemePreference.mekaar.toJson()),
        });

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('reply_mekaar_scope'),
            child: MaterialApp(
              theme: ThemeData.light(),
              home: Scaffold(
                body: ChatBubble(
                  message: reply,
                  isMe: true,
                  replyToMessage: target,
                  replyToSenderName: 'Budi',
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(ComicFlashbackQuote), findsNothing);
      },
    );

    testWidgets(
      'T7: Obrolan grup Comic merender ComicPortraitFrame & ComicNameplate, sedangkan 1:1 tidak',
      (tester) async {
        final msg = buildMessage(
          id: 'msg-group',
          senderId: 'user-rina-123',
          content: 'Kita kumpul di basecamp!',
        );

        SharedPreferences.setMockInitialValues({
          'mekaar_chat_theme_pref': jsonEncode(ChatThemePreference.comic.toJson()),
        });

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('group_comic_scope'),
            child: MaterialApp(
              theme: ThemeData.light(),
              home: Scaffold(
                body: ChatBubble(
                  message: msg,
                  isMe: false,
                  showSenderAvatar: true,
                  senderName: 'Rina',
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(ComicPortraitFrame), findsOneWidget);
        expect(find.byType(ComicNameplate), findsOneWidget);
        expect(find.text('RINA'), findsOneWidget);

        await tester.pumpWidget(
          ProviderScope(
            key: const ValueKey('dm_comic_scope'),
            child: MaterialApp(
              theme: ThemeData.light(),
              home: Scaffold(
                body: ChatBubble(
                  message: msg,
                  isMe: false,
                  showSenderAvatar: false,
                  senderName: null,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(ComicPortraitFrame), findsNothing);
        expect(find.byType(ComicNameplate), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'T9 & ReadReceiptIcon: VideoBubble(isComic: true) merender bersih dan readColor kustom dipakai saat status read',
      (tester) async {
        final videoMsg = buildMessage(
          id: 'vid-1',
          type: MessageType.video,
          content: '',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  VideoBubble(
                    message: videoMsg,
                    textColor: MekaarComicPalette.dark.outgoingText,
                    isMe: true,
                    isComic: true,
                  ),
                  ReadReceiptIcon(
                    status: ReadReceiptStatus.read,
                    color: Colors.grey,
                    readColor: MekaarComicPalette.dark.readCheck,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(VideoBubble), findsOneWidget);
        final iconWidget = tester.widget<Icon>(
          find.byIcon(MekaarIcons.receiptRead),
        );
        expect(iconWidget.color, equals(MekaarComicPalette.dark.readCheck));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
