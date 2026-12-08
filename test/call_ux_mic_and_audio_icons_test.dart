import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:mekaar_chat/core/constants/icons.dart';
import 'package:mekaar_chat/core/constants/webrtc_config.dart';
import 'package:mekaar_chat/core/widgets/call_audio_output_sheet.dart';
import 'package:mekaar_chat/data/services/webrtc_signaling_service.dart';
import 'package:mekaar_chat/features/chat/screens/call_screen.dart';
import 'package:mekaar_chat/features/chat/utils/call_audio_output_helper.dart';
import 'package:solar_icons/solar_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _RecordingRealtimeChannel extends RealtimeChannel {
  final List<({String event, Map<String, dynamic> payload})> sentMessages = [];

  _RecordingRealtimeChannel()
    : super('room_call:test', RealtimeClient('ws://localhost:1234/realtime'));

  @override
  Future<ChannelResponse> sendBroadcastMessage({
    required String event,
    required Map<String, dynamic> payload,
  }) async {
    sentMessages.add((event: event, payload: payload));
    return ChannelResponse.ok;
  }

  @override
  Future<String> unsubscribe([Duration? timeout]) async => 'ok';
}

class _FakeSupabaseClient extends SupabaseClient {
  _FakeSupabaseClient()
    : super('https://example.supabase.co', 'public-anon-key');

  @override
  Future<String> removeChannel(RealtimeChannel channel) async => 'ok';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('T1 — Ephemeral remote mic-muted signaling & chip', () {
    test(
      'sendMediaState mengirim broadcast media_state & handleRemoteMediaStateForTest memicu callback lalu reset di cleanUp',
      () async {
        final service = WebRtcSignalingService(
          _FakeSupabaseClient(),
          configuration: WebRtcConfig.buildIceConfiguration(),
        );
        final channel = _RecordingRealtimeChannel();
        service.setChannelForTest(channel);

        final received = <bool>[];
        service.onRemoteMediaStateChanged = received.add;

        await service.sendMediaState('caller-1', micMuted: true);
        await service.sendMediaState('caller-1', micMuted: false);

        expect(channel.sentMessages, hasLength(2));
        expect(channel.sentMessages[0].event, equals('signal'));
        expect(
          channel.sentMessages[0].payload['signal_type'],
          equals('media_state'),
        );
        expect(
          channel.sentMessages[0].payload['data'],
          equals({'micMuted': true}),
        );
        expect(
          channel.sentMessages[1].payload['data'],
          equals({'micMuted': false}),
        );

        service.handleRemoteMediaStateForTest(true);
        expect(service.remoteMicMuted, isTrue);

        service.handleRemoteMediaStateForTest(false);
        expect(service.remoteMicMuted, isFalse);
        expect(received, equals([true, false]));

        service.handleRemoteMediaStateForTest(true);
        await service.cleanUp();
        expect(service.remoteMicMuted, isFalse);
      },
    );

    testWidgets(
      'CallRemoteMutedChip merender teks "{nama} mematikan mikrofon", SVG mic-coret, & Semantics liveRegion',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Center(
                child: CallRemoteMutedChip(chatName: 'Budi'),
              ),
            ),
          ),
        );

        expect(find.text('Budi mematikan mikrofon'), findsOneWidget);
        expect(find.byType(SvgPicture), findsOneWidget);
        expect(
          tester.getSemantics(find.byType(CallRemoteMutedChip)),
          matchesSemantics(
            label: 'Budi mematikan mikrofon',
            isLiveRegion: true,
          ),
        );
      },
    );
  });

  group('T2 — Solar microphone-off SVG asset & guard icons.dart', () {
    test(
      'assets/icon/microphone-off.svg tersedia dengan markup SVG valid & MekaarIcons bersih dari jebakan glyph volume',
      () {
        expect(
          MekaarIcons.micOffSvgAsset,
          equals('assets/icon/microphone-off.svg'),
        );

        final svgFile = File(MekaarIcons.micOffSvgAsset);
        expect(svgFile.existsSync(), isTrue);
        final svgSource = svgFile.readAsStringSync();
        expect(svgSource, contains('<svg'));
        expect(svgSource, contains('viewBox="0 0 24 24"'));
        expect(svgSource, contains('fill="currentColor"'));

        final iconsSource = File('lib/core/constants/icons.dart').readAsStringSync();
        expect(
          RegExp(r'mic[A-Za-z0-9_]*\s*=\s*SolarIcons[A-Za-z]*\.(muted|volume[A-Za-z]*)')
              .hasMatch(iconsSource),
          isFalse,
        );
        expect(iconsSource.contains('micOffSmall'), isFalse);
      },
    );
  });

  group('T3 — SSOT ikon rute audio berbasis perangkat (Bold)', () {
    test(
      'audioOutputIconForKind memetakan 4 rute ke glyph perangkat Bold tanpa ikon volume',
      () {
        final bt = audioOutputIconForKind(audioOutputBluetooth);
        final wired = audioOutputIconForKind(audioOutputWiredHeadset);
        final speaker = audioOutputIconForKind(audioOutputSpeaker);
        final earpiece = audioOutputIconForKind(audioOutputEarpiece);

        expect(bt, equals(SolarIconsBold.bluetoothWave));
        expect(wired, equals(SolarIconsBold.headphonesRound));
        expect(speaker, equals(SolarIconsBold.speaker));
        expect(earpiece, equals(SolarIconsBold.phone));

        final forbiddenVolumeIcons = <IconData>{
          SolarIconsBold.volumeLoud,
          SolarIconsBold.volumeSmall,
          SolarIconsOutline.volumeLoud,
          SolarIconsOutline.volumeSmall,
          SolarIconsBold.muted,
        };
        for (final icon in [bt, wired, speaker, earpiece]) {
          expect(forbiddenVolumeIcons.contains(icon), isFalse);
        }
      },
    );

    testWidgets(
      'CallAudioOutputSheet merender ikon perangkat yang identik dengan audioOutputIconForKind',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      CallAudioOutputSheet.show(
                        context: context,
                        activeKind: audioOutputEarpiece,
                        devices: const [
                          CallAudioOutputDevice(
                            deviceId: audioOutputSpeaker,
                            label: 'Speaker',
                            kind: audioOutputSpeaker,
                          ),
                          CallAudioOutputDevice(
                            deviceId: audioOutputEarpiece,
                            label: 'Earpiece',
                            kind: audioOutputEarpiece,
                          ),
                        ],
                      );
                    },
                    child: const Text('Buka Sheet'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Buka Sheet'));
        await tester.pumpAndSettle();

        expect(find.byIcon(SolarIconsBold.speaker), findsOneWidget);
        expect(find.byIcon(SolarIconsBold.phone), findsOneWidget);
        expect(find.byIcon(SolarIconsBold.volumeLoud), findsNothing);
        expect(find.byIcon(SolarIconsOutline.volumeSmall), findsNothing);
      },
    );
  });
}
