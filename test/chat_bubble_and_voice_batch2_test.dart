import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mekaar_chat/core/widgets/chat_bubble.dart';
import 'package:mekaar_chat/data/models/message_model.dart';

class _FakeAudioPlayer extends Fake implements AudioPlayer {
  final StreamController<PlayerState> stateController =
      StreamController<PlayerState>.broadcast();
  final StreamController<Duration> durationController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> positionController =
      StreamController<Duration>.broadcast();
  final StreamController<void> completeController =
      StreamController<void>.broadcast();

  final List<double> recordedRates = <double>[];
  final List<Duration> recordedSeeks = <Duration>[];
  final List<Source> recordedPlays = <Source>[];
  bool shouldThrowOnPlay = false;

  @override
  Stream<PlayerState> get onPlayerStateChanged => stateController.stream;

  @override
  Stream<Duration> get onDurationChanged => durationController.stream;

  @override
  Stream<Duration> get onPositionChanged => positionController.stream;

  @override
  Stream<void> get onPlayerComplete => completeController.stream;

  @override
  Future<void> setPlaybackRate(double playbackRate) async {
    recordedRates.add(playbackRate);
  }

  @override
  Future<void> seek(Duration position) async {
    recordedSeeks.add(position);
  }

  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    if (shouldThrowOnPlay) {
      throw Exception('Audio decode error');
    }
    recordedPlays.add(source);
    stateController.add(PlayerState.playing);
  }

  @override
  Future<void> pause() async {
    stateController.add(PlayerState.paused);
  }

  Future<void> closeControllers() async {
    await stateController.close();
    await durationController.close();
    await positionController.close();
    await completeController.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('id_ID', null);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Batch 2 — B1 Label "diedit" pada ChatBubble bertema', () {
    final ts = DateTime.parse('2026-12-06T10:15:00Z');

    testWidgets(
      'B1: pesan teks biasa dengan isEdited=true menampilkan "diedit", isEdited=false dan pesan terhapus tidak menampilkannya',
      (tester) async {
        final editedMsg = Message(
          id: 'msg_edited_1',
          roomId: 'room_b1',
          senderId: 'user_1',
          content: 'Teks setelah diedit',
          type: MessageType.text,
          editedAt: ts.add(const Duration(minutes: 1)),
          createdAt: ts,
          updatedAt: ts.add(const Duration(minutes: 1)),
        );
        final uneditedMsg = Message(
          id: 'msg_normal_1',
          roomId: 'room_b1',
          senderId: 'user_1',
          content: 'Teks biasa tanpa edit',
          type: MessageType.text,
          createdAt: ts,
          updatedAt: ts,
        );
        final deletedEditedMsg = Message(
          id: 'msg_deleted_1',
          roomId: 'room_b1',
          senderId: 'user_1',
          content: 'Dihapus',
          type: MessageType.text,
          editedAt: ts.add(const Duration(minutes: 1)),
          isDeleted: true,
          createdAt: ts,
          updatedAt: ts,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Column(
                  children: [
                    ChatBubble(message: editedMsg, isMe: true),
                    ChatBubble(message: uneditedMsg, isMe: false),
                    ChatBubble(message: deletedEditedMsg, isMe: true),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Teks setelah diedit'), findsOneWidget);
        expect(find.text('Teks biasa tanpa edit'), findsOneWidget);
        // Hanya 1 bubble (editedMsg) yang menampilkan 'diedit '.
        expect(find.text('diedit '), findsOneWidget);
      },
    );
  });

  group('Batch 2 — B6 Voice Note (Kecepatan, Seek, & Error Snackbar)', () {
    final ts = DateTime.parse('2026-12-06T10:20:00Z');

    test('B6 helper: siklus kecepatan 1x -> 1.5x -> 2x -> 1x & kalkulasi seek proporsional', () {
      expect(nextVoicePlaybackRate(1.0), equals(1.5));
      expect(nextVoicePlaybackRate(1.5), equals(2.0));
      expect(nextVoicePlaybackRate(2.0), equals(1.0));

      expect(formatVoicePlaybackRate(1.0), equals('1x'));
      expect(formatVoicePlaybackRate(1.5), equals('1.5x'));
      expect(formatVoicePlaybackRate(2.0), equals('2x'));

      expect(
        resolveVoiceSeekTarget(
          localDx: 50,
          waveformWidth: 100,
          totalDuration: const Duration(seconds: 20),
        ),
        equals(const Duration(seconds: 10)),
      );
      expect(
        resolveVoiceSeekTarget(
          localDx: -20,
          waveformWidth: 100,
          totalDuration: const Duration(seconds: 20),
        ),
        equals(Duration.zero),
      );
      expect(
        resolveVoiceSeekTarget(
          localDx: 150,
          waveformWidth: 100,
          totalDuration: const Duration(seconds: 20),
        ),
        equals(const Duration(seconds: 20)),
      );
    });

    testWidgets(
      'B6: mengetuk chip kecepatan bersiklus 1x -> 1.5x -> 2x -> 1x dan memanggil setPlaybackRate',
      (tester) async {
        final fakePlayer = _FakeAudioPlayer();
        addTearDown(fakePlayer.closeControllers);

        final voiceMsg = Message(
          id: 'voice_1',
          roomId: 'room_b6',
          senderId: 'user_1',
          content: '',
          type: MessageType.voice,
          mediaUrl: 'https://example.com/audio.m4a',
          createdAt: ts,
          updatedAt: ts,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Center(
                  child: VoiceBubblePlayer(
                    message: voiceMsg,
                    isMe: true,
                    textColor: Colors.white,
                    player: fakePlayer,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('1x'), findsOneWidget);

        await tester.tap(find.text('1x'));
        await tester.pump();
        expect(find.text('1.5x'), findsOneWidget);

        await tester.tap(find.text('1.5x'));
        await tester.pump();
        expect(find.text('2x'), findsOneWidget);

        await tester.tap(find.text('2x'));
        await tester.pump();
        expect(find.text('1x'), findsOneWidget);

        expect(fakePlayer.recordedRates, equals(<double>[1.5, 2.0, 1.0]));
      },
    );

    testWidgets(
      'B6: mengetuk tengah waveform saat durasi 20 detik melakukan seek ke 10 detik',
      (tester) async {
        final fakePlayer = _FakeAudioPlayer();
        addTearDown(fakePlayer.closeControllers);

        final voiceMsg = Message(
          id: 'voice_seek_1',
          roomId: 'room_b6',
          senderId: 'user_2',
          content: '',
          type: MessageType.voice,
          mediaUrl: 'https://example.com/audio2.m4a',
          createdAt: ts,
          updatedAt: ts,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Center(
                  child: VoiceBubblePlayer(
                    message: voiceMsg,
                    isMe: false,
                    textColor: Colors.black,
                    player: fakePlayer,
                  ),
                ),
              ),
            ),
          ),
        );

        fakePlayer.durationController.add(const Duration(seconds: 20));
        await tester.pump();

        // Cari area waveform selebar 100 px
        final waveformFinder = find.byWidgetPredicate(
          (w) => w is SizedBox && w.width == 100.0 && w.height == 20.0,
        );
        expect(waveformFinder, findsOneWidget);

        final waveformGestureFinder = find
            .ancestor(of: waveformFinder, matching: find.byType(GestureDetector))
            .first;
        await tester.tap(waveformGestureFinder);
        await tester.pump();

        expect(fakePlayer.recordedSeeks, isNotEmpty);
        expect(
          fakePlayer.recordedSeeks.last.inSeconds,
          closeTo(10, 1),
        );
      },
    );

    testWidgets(
      'B6: kegagalan unduh/decrypt atau play menampilkan MekaarSnackbar.error',
      (tester) async {
        final fakePlayer = _FakeAudioPlayer()..shouldThrowOnPlay = true;
        addTearDown(fakePlayer.closeControllers);

        final voiceMsg = Message(
          id: 'voice_err_1',
          roomId: 'room_b6',
          senderId: 'user_2',
          content: '',
          type: MessageType.voice,
          mediaUrl: 'https://example.com/corrupt.m4a',
          createdAt: ts,
          updatedAt: ts,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: Center(
                  child: VoiceBubblePlayer(
                    message: voiceMsg,
                    isMe: false,
                    textColor: Colors.black,
                    player: fakePlayer,
                    mediaLoaderOverride: (_) async => File('dummy_voice.m4a'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final playFinder = find.bySemanticsLabel('Putar pesan suara');
        expect(playFinder, findsOneWidget);
        await tester.tap(playFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(
          find.text('Pesan suara tidak dapat diputar'),
          findsOneWidget,
        );
      },
    );
  });
}
