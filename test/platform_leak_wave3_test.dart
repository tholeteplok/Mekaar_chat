import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/core/services/mekaar_clipboard_service.dart';
import 'package:mekaar_chat/core/widgets/bubbles/bubble_media_helper.dart';
import 'package:mekaar_chat/core/widgets/bubbles/message_context_menu.dart';
import 'package:mekaar_chat/data/models/message_model.dart';

Message _makeTextMessage({
  required String id,
  required bool isViewOnce,
}) {
  final now = DateTime.utc(2026, 12, 4, 9, 0, 0);
  return Message(
    id: id,
    roomId: 'room_wave3',
    senderId: 'sender_1',
    content: 'Pesan rahasia E2EE',
    type: MessageType.text,
    isViewOnce: isViewOnce,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Gelombang 3 Kebocoran Platform Android (P-07, P-09, P-10)', () {
    tearDown(() {
      MekaarClipboardService.cancelPendingClear();
      MekaarClipboardService.writerOverride = null;
    });

    test(
      'P-07: MekaarClipboardService menandai sensitif, membersihkan otomatis pasca jeda, dan mereset timer saat salin ulang',
      () async {
        final recorded = <({String text, bool sensitive})>[];
        MekaarClipboardService.writerOverride = (text, {required sensitive}) async {
          recorded.add((text: text, sensitive: sensitive));
        };

        await MekaarClipboardService.copySensitive(
          'token-rahasia-1',
          clearAfter: const Duration(milliseconds: 60),
        );
        expect(recorded.length, 1);
        expect(recorded.first.text, 'token-rahasia-1');
        expect(recorded.first.sensitive, isTrue);

        // Salinan baru sebelum 60ms harus membatalkan timer lama dan menunda clear
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await MekaarClipboardService.copySensitive(
          'token-rahasia-2',
          clearAfter: const Duration(milliseconds: 80),
        );
        expect(recorded.length, 2);
        expect(recorded[1].text, 'token-rahasia-2');

        // Tunggu 50ms lagi (melewati timer pertama 60ms, belum melewati timer kedua 80ms)
        await Future<void>.delayed(const Duration(milliseconds: 45));
        expect(recorded.length, 2);

        // Tunggu hingga timer kedua selesai -> clipboard dibersihkan
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(recorded.length, 3);
        expect(recorded.last.text, isEmpty);
        expect(recorded.last.sensitive, isFalse);
      },
    );

    testWidgets(
      'P-07: MessageContextMenu menyembunyikan tombol Salin Teks pada pesan view-once',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MessageContextMenu(
                  message: _makeTextMessage(id: 'm_normal', isViewOnce: false),
                  isMe: false,
                  canDelete: false,
                  canEdit: false,
                  canForward: false,
                ),
              ),
            ),
          ),
        );
        expect(find.text('Salin Teks'), findsOneWidget);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: MessageContextMenu(
                  message: _makeTextMessage(id: 'm_once', isViewOnce: true),
                  isMe: false,
                  canDelete: false,
                  canEdit: false,
                  canForward: false,
                ),
              ),
            ),
          ),
        );
        expect(find.text('Salin Teks'), findsNothing);
      },
    );

    test(
      'P-10: BubbleMediaHelper.shredDecryptedCacheForMessage hanya memusnahkan file decrypted milik messageId target',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('mekaar_wave3_shred_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final targetJpg = File('${tempDir.path}/decrypted_msg_target.jpg')
          ..writeAsBytesSync(const [1, 2, 3, 4]);
        final targetMp4 = File('${tempDir.path}/decrypted_msg_target.mp4')
          ..writeAsBytesSync(const [5, 6, 7, 8]);
        final otherFile = File('${tempDir.path}/decrypted_msg_other.jpg')
          ..writeAsBytesSync(const [9, 10, 11, 12]);

        final count = await BubbleMediaHelper.shredDecryptedCacheForMessage(
          'msg_target',
          tempDirOverride: tempDir,
        );

        expect(count, 2);
        expect(targetJpg.existsSync(), isFalse);
        expect(targetMp4.existsSync(), isFalse);
        expect(otherFile.existsSync(), isTrue);
      },
    );

    test(
      'P-09: provider_paths.xml mempersempit external-path dan tidak lagi membuka path="."',
      () {
        final file = File('android/app/src/main/res/xml/provider_paths.xml');
        expect(file.existsSync(), isTrue);
        final content = file.readAsStringSync();

        expect(
          RegExp(r'<external-path[^>]*path="\."').hasMatch(content),
          isFalse,
        );
        expect(content, contains('Download/Mekaar/'));
      },
    );
  });
}
