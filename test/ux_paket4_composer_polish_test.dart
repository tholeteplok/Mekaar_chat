import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mekaar_chat/core/utils/chat_text_formatter.dart';
import 'package:mekaar_chat/core/widgets/mekaar_link_text.dart';
import 'package:mekaar_chat/data/models/chat_theme_model.dart';
import 'package:mekaar_chat/data/models/emoji_pack_model.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/features/chat/providers/emoji_pack_provider.dart';
import 'package:mekaar_chat/features/chat/widgets/chat_composer.dart';
import 'package:mekaar_chat/features/settings/providers/chat_theme_provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeChatThemeNotifier extends ChatThemeNotifier {
  _FakeChatThemeNotifier() : super() {
    state = const AsyncValue.data(ChatThemePreference());
  }
}

class _FakeEmojiCatalogController extends EmojiCatalogController {
  @override
  Future<List<EmojiPack>> build() async => const [];
}

class _FakeInstalledPacksController extends InstalledPacksController {
  @override
  InstalledPacksState build() => const InstalledPacksState(slugs: {});
}

class _FakeAudioRecorder extends Fake implements AudioRecorder {
  bool granted = true;
  bool pausedCalled = false;
  bool resumedCalled = false;
  bool stoppedCalled = false;
  String? lastStartedPath;

  @override
  Future<bool> hasPermission({bool request = true}) async => granted;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    lastStartedPath = path;
    File(path).writeAsBytesSync(const [1, 2, 3, 4, 5, 6]);
  }

  @override
  Future<void> pause() async {
    pausedCalled = true;
  }

  @override
  Future<void> resume() async {
    resumedCalled = true;
  }

  @override
  Future<String?> stop() async {
    stoppedCalled = true;
    return lastStartedPath;
  }

  @override
  Future<void> dispose() async {}
}

class _FakeAudioPlayer extends Fake implements AudioPlayer {
  final StreamController<PlayerState> _stateCtrl =
      StreamController<PlayerState>.broadcast();
  final StreamController<Duration> _posCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<void> _completeCtrl =
      StreamController<void>.broadcast();

  bool playCalled = false;
  bool pauseCalled = false;
  bool stopCalled = false;

  @override
  Stream<PlayerState> get onPlayerStateChanged => _stateCtrl.stream;

  @override
  Stream<Duration> get onPositionChanged => _posCtrl.stream;

  @override
  Stream<Duration> get onDurationChanged => _durCtrl.stream;

  @override
  Stream<void> get onPlayerComplete => _completeCtrl.stream;

  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    playCalled = true;
    _stateCtrl.add(PlayerState.playing);
  }

  @override
  Future<void> pause() async {
    pauseCalled = true;
    _stateCtrl.add(PlayerState.paused);
  }

  @override
  Future<void> stop() async {
    stopCalled = true;
    _stateCtrl.add(PlayerState.stopped);
  }

  @override
  Future<void> dispose() async {
    await _stateCtrl.close();
    await _posCtrl.close();
    await _durCtrl.close();
    await _completeCtrl.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('L3-1 & L3-2: ChatTextFormatter Unit Tests', () {
    test('parses bold, italic, strikethrough, monospace, and @mention', () {
      const sample =
          'Halo *andi*, tolong _cek_ ~status~ di `main.dart` ya @budi.';
      final segments = ChatTextFormatter.parse(sample);

      expect(segments, [
        const ChatTextSegment('Halo ', ChatTextSpanKind.plain),
        const ChatTextSegment('andi', ChatTextSpanKind.bold),
        const ChatTextSegment(', tolong ', ChatTextSpanKind.plain),
        const ChatTextSegment('cek', ChatTextSpanKind.italic),
        const ChatTextSegment(' ', ChatTextSpanKind.plain),
        const ChatTextSegment('status', ChatTextSpanKind.strikethrough),
        const ChatTextSegment(' di ', ChatTextSpanKind.plain),
        const ChatTextSegment('main.dart', ChatTextSpanKind.monospace),
        const ChatTextSegment(' ya ', ChatTextSpanKind.plain),
        const ChatTextSegment('@budi', ChatTextSpanKind.mention),
        const ChatTextSegment('.', ChatTextSpanKind.plain),
      ]);
    });

    test('protects snake_case, math multiplication, email, and backtick literals', () {
      expect(
        ChatTextFormatter.parse('variabel snake_case_name dan 2*3*4'),
        [
          const ChatTextSegment(
            'variabel snake_case_name dan 2*3*4',
            ChatTextSpanKind.plain,
          ),
        ],
      );

      expect(
        ChatTextFormatter.parse('kirim ke nama@example.com sekarang'),
        [
          const ChatTextSegment(
            'kirim ke nama@example.com sekarang',
            ChatTextSpanKind.plain,
          ),
        ],
      );

      expect(
        ChatTextFormatter.parse('pakai `*literal* _tidak_ubah_`'),
        [
          const ChatTextSegment('pakai ', ChatTextSpanKind.plain),
          const ChatTextSegment('*literal* _tidak_ubah_', ChatTextSpanKind.monospace),
        ],
      );
    });

    test('wrapSelection wraps selected words and preserves boundary whitespace', () {
      const value = TextEditingValue(
        text: 'pesan penting sekali',
        selection: TextSelection(baseOffset: 6, extentOffset: 14),
      );
      final formatted = ChatTextFormatter.wrapSelection(value, '*');
      expect(formatted.text, 'pesan *penting* sekali');
      expect(formatted.selection, const TextSelection.collapsed(offset: 16));
    });

    test('extractActiveMentionQuery and applyMention resolve cursor mention cleanly', () {
      const typingAt = TextEditingValue(
        text: 'Halo @an',
        selection: TextSelection.collapsed(offset: 8),
      );
      expect(ChatTextFormatter.extractActiveMentionQuery(typingAt), 'an');

      const typingEmail = TextEditingValue(
        text: 'emailku@gm',
        selection: TextSelection.collapsed(offset: 10),
      );
      expect(ChatTextFormatter.extractActiveMentionQuery(typingEmail), isNull);

      final applied = ChatTextFormatter.applyMention(typingAt, 'andi_k');
      expect(applied.text, 'Halo @andi_k ');
      expect(applied.selection, const TextSelection.collapsed(offset: 13));
    });
  });

  group('L3-1 & L3-2: MekaarLinkText Rich Formatting & URL Safety', () {
    testWidgets('renders rich styles while keeping underscore URLs intact and highlighting search', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MekaarLinkText(
              text: '*Penting* cek https://example.com/a_b_c @andi',
              baseStyle: TextStyle(fontSize: 16, color: Colors.black),
              highlightQuery: 'Penting',
            ),
          ),
        ),
      );

      final richText = tester.widget<Text>(find.byType(Text));
      expect(richText.textSpan, isNotNull);
      final plainText = richText.textSpan!.toPlainText();
      expect(plainText, 'Penting cek https://example.com/a_b_c @andi');

      final rootSpan = richText.textSpan! as TextSpan;
      final children = rootSpan.children!.cast<TextSpan>();
      expect(
        children.any(
          (s) =>
              s.text == 'Penting' &&
              s.style?.fontWeight == FontWeight.w700 &&
              s.style?.backgroundColor != null,
        ),
        isTrue,
      );
      expect(
        children.any(
          (s) =>
              s.text == 'https://example.com/a_b_c' &&
              s.style?.decoration == TextDecoration.underline,
        ),
        isTrue,
      );
      expect(
        children.any(
          (s) => s.text == '@andi' && s.style?.fontWeight == FontWeight.w700,
        ),
        isTrue,
      );
    });
  });

  group('L3-2, L3-4 & Regression Guard: ChatComposer Integration', () {
    Widget buildComposerHarness({
      required TextEditingController controller,
      FocusNode? focusNode,
      List<GroupMentionCandidate> mentionCandidates = const [],
      AudioRecorder? audioRecorder,
      AudioPlayer? voicePreviewPlayer,
      Future<Directory> Function()? tempDirProvider,
      Future<File> Function(File file)? audioCompressor,
      Future<bool> Function(String path)? shredFile,
      Future<void> Function(
        File file,
        MessageType type, {
        String? caption,
        bool? isViewOnce,
        String? albumId,
      })?
      onSendMedia,
      ValueChanged<bool>? onEmojiPanelVisibilityChanged,
    }) {
      return ProviderScope(
        overrides: [
          chatThemeProvider.overrideWith((_) => _FakeChatThemeNotifier()),
          emojiCatalogProvider.overrideWith(_FakeEmojiCatalogController.new),
          installedPacksProvider.overrideWith(_FakeInstalledPacksController.new),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ChatComposer(
                controller: controller,
                focusNode: focusNode,
                replyMessage: null,
                onSend: () {},
                onCancelReply: () {},
                mentionCandidates: mentionCandidates,
                audioRecorder: audioRecorder,
                voicePreviewPlayer: voicePreviewPlayer,
                tempDirProvider: tempDirProvider,
                audioCompressor: audioCompressor,
                shredFile: shredFile,
                onSendMedia: onSendMedia,
                onEmojiPanelVisibilityChanged: onEmojiPanelVisibilityChanged,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('L3-2: typing @ in group opens autocomplete panel and inserts handle on tap', (
      tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      const candidates = [
        GroupMentionCandidate(
          id: 'u1',
          username: 'andi_k',
          displayName: 'Andi Kurniawan',
        ),
        GroupMentionCandidate(
          id: 'u2',
          username: 'budi_s',
          displayName: 'Budi Santoso',
        ),
      ];

      await tester.pumpWidget(
        buildComposerHarness(
          controller: controller,
          mentionCandidates: candidates,
        ),
      );
      await tester.pump();

      controller.value = const TextEditingValue(
        text: 'Halo @and',
        selection: TextSelection.collapsed(offset: 9),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('mention_autocomplete_panel')), findsOneWidget);
      expect(find.byKey(const ValueKey('mention_candidate_u1')), findsOneWidget);
      expect(find.byKey(const ValueKey('mention_candidate_u2')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('mention_candidate_u1')));
      await tester.pump();

      expect(controller.text, 'Halo @andi_k ');
      expect(find.byKey(const ValueKey('mention_autocomplete_panel')), findsNothing);
    });

    testWidgets('L3-2: typing @ in 1-on-1 chat without candidates never opens panel', (
      tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        buildComposerHarness(controller: controller),
      );
      await tester.pump();

      controller.value = const TextEditingValue(
        text: 'Halo @and',
        selection: TextSelection.collapsed(offset: 9),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('mention_autocomplete_panel')), findsNothing);
    });

    testWidgets('L3-4: voice recorder supports pause, resume, preview playback, and send/discard', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('mekaar_voice_test_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final controller = TextEditingController();
      final recorder = _FakeAudioRecorder();
      final previewPlayer = _FakeAudioPlayer();
      addTearDown(controller.dispose);
      addTearDown(previewPlayer.dispose);

      var sentVoiceCount = 0;
      MessageType? sentType;
      final shreddedPaths = <String>[];

      await tester.pumpWidget(
        buildComposerHarness(
          controller: controller,
          audioRecorder: recorder,
          voicePreviewPlayer: previewPlayer,
          tempDirProvider: () async => tempDir,
          audioCompressor: (file) async => file,
          shredFile: (path) async {
            shreddedPaths.add(path);
            final f = File(path);
            if (f.existsSync()) f.deleteSync();
            return true;
          },
          onSendMedia: (file, type, {caption, isViewOnce, albumId}) async {
            sentVoiceCount++;
            sentType = type;
          },
        ),
      );
      await tester.pump();

      // Mulai rekam suara
      await tester.tap(find.bySemanticsLabel('Rekam suara'));
      await tester.pump();
      expect(find.byKey(const ValueKey('voice_recording_bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice_pause_btn')), findsOneWidget);

      // Jeda rekam -> tampil tombol lanjut
      await tester.tap(find.byKey(const ValueKey('voice_pause_btn')));
      await tester.pump();
      expect(recorder.pausedCalled, isTrue);
      expect(find.byKey(const ValueKey('voice_resume_btn')), findsOneWidget);

      // Lanjut rekam -> kembali ke tombol jeda
      await tester.tap(find.byKey(const ValueKey('voice_resume_btn')));
      await tester.pump();
      expect(recorder.resumedCalled, isTrue);
      expect(find.byKey(const ValueKey('voice_pause_btn')), findsOneWidget);

      // Stop ke mode pratinjau
      await tester.tap(find.byKey(const ValueKey('voice_stop_preview_btn')));
      await tester.pump();
      expect(recorder.stoppedCalled, isTrue);
      expect(find.byKey(const ValueKey('voice_preview_bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice_preview_play_btn')), findsOneWidget);

      // Putar & jeda pratinjau
      await tester.tap(find.byKey(const ValueKey('voice_preview_play_btn')));
      await tester.pump();
      expect(previewPlayer.playCalled, isTrue);

      await tester.tap(find.byKey(const ValueKey('voice_preview_play_btn')));
      await tester.pump();
      expect(previewPlayer.pauseCalled, isTrue);

      // Kirim hasil pratinjau
      await tester.tap(find.byKey(const ValueKey('voice_preview_send_btn')));
      await tester.pump();

      expect(sentVoiceCount, 1);
      expect(sentType, MessageType.voice);
      expect(shreddedPaths, contains(recorder.lastStartedPath));
      expect(find.byKey(const ValueKey('voice_preview_bar')), findsNothing);
    });

    testWidgets('L3-4: discarding voice preview shreds temp file without sending', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('mekaar_voice_discard_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final controller = TextEditingController();
      final recorder = _FakeAudioRecorder();
      final previewPlayer = _FakeAudioPlayer();
      addTearDown(controller.dispose);
      addTearDown(previewPlayer.dispose);

      var sentVoiceCount = 0;
      final shreddedPaths = <String>[];

      await tester.pumpWidget(
        buildComposerHarness(
          controller: controller,
          audioRecorder: recorder,
          voicePreviewPlayer: previewPlayer,
          tempDirProvider: () async => tempDir,
          audioCompressor: (file) async => file,
          shredFile: (path) async {
            shreddedPaths.add(path);
            final f = File(path);
            if (f.existsSync()) f.deleteSync();
            return true;
          },
          onSendMedia: (file, type, {caption, isViewOnce, albumId}) async {
            sentVoiceCount++;
          },
        ),
      );
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Rekam suara'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('voice_stop_preview_btn')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('voice_preview_play_btn')));
      await tester.pump();

      final recordedFile = File(recorder.lastStartedPath!);
      expect(recordedFile.existsSync(), isTrue);

      await tester.tap(find.byKey(const ValueKey('voice_preview_discard_btn')));
      await tester.pump();

      expect(sentVoiceCount, 0);
      expect(previewPlayer.stopCalled, isTrue);
      expect(shreddedPaths, contains(recorder.lastStartedPath));
      expect(find.byKey(const ValueKey('voice_preview_bar')), findsNothing);
      expect(recordedFile.existsSync(), isFalse);
    });

    testWidgets('Regression guard #1: emoji panel and keyboard focus remain mutually exclusive', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      bool? lastPanelState;
      await tester.pumpWidget(
        buildComposerHarness(
          controller: controller,
          focusNode: focusNode,
          onEmojiPanelVisibilityChanged: (open) => lastPanelState = open,
        ),
      );
      await tester.pump();

      // Buka panel emoji
      await tester.tap(find.byTooltip('Emoji'));
      await tester.pump();
      expect(lastPanelState, isTrue);
      expect(focusNode.hasFocus, isFalse);

      // Ketuk kolom teks -> panel emoji wajib tertutup
      await tester.tap(find.byKey(const ValueKey('chat_composer_text_field')));
      await tester.pump();
      expect(lastPanelState, isFalse);
    });
  });
}
