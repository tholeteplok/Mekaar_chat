import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:mekaar_chat/data/services/webrtc_signaling_service.dart';
import 'package:mekaar_chat/features/chat/screens/call_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeMediaStreamTrack extends Fake implements MediaStreamTrack {
  @override
  final String? id;

  @override
  final String? kind;

  _FakeMediaStreamTrack({this.id = 'track-1', this.kind = 'audio'});
}

class _FakeMediaStream extends Fake implements MediaStream {
  final List<MediaStreamTrack> audioTracks;
  final List<MediaStreamTrack> videoTracks;

  _FakeMediaStream({
    List<MediaStreamTrack>? audioTracks,
    List<MediaStreamTrack>? videoTracks,
  }) : audioTracks = audioTracks ?? <MediaStreamTrack>[],
       videoTracks = videoTracks ?? <MediaStreamTrack>[];

  @override
  List<MediaStreamTrack> getAudioTracks() => audioTracks;

  @override
  List<MediaStreamTrack> getVideoTracks() => videoTracks;
}

class FakeRealtimeChannel extends RealtimeChannel {
  Function(Map<String, dynamic>)? onBroadcastCallback;

  RealtimeSubscribeStatus lastStatus = RealtimeSubscribeStatus.closed;

  FakeRealtimeChannel()
    : super('room_call:test', RealtimeClient('ws://localhost:1234/realtime'));

  @override
  RealtimeChannel onBroadcast({
    required String event,
    required void Function(Map<String, dynamic> payload) callback,
  }) {
    onBroadcastCallback = callback;
    return this;
  }

  @override
  RealtimeChannel subscribe([
    void Function(RealtimeSubscribeStatus status, Object? error)? callback,
    Duration? timeout,
  ]) {
    Future.microtask(() {
      lastStatus = RealtimeSubscribeStatus.subscribed;
      callback?.call(RealtimeSubscribeStatus.subscribed, null);
    });
    return this;
  }

  @override
  Future<String> unsubscribe([Duration? timeout]) async => 'ok';

  @override
  Future<ChannelResponse> sendBroadcastMessage({
    required String event,
    required Map<String, dynamic> payload,
  }) async => ChannelResponse.ok;

  void simulateIncoming(Map<String, dynamic> payload) {
    onBroadcastCallback?.call(payload);
  }
}

class FakeSupabaseClient extends SupabaseClient {
  final FakeRealtimeChannel _channel = FakeRealtimeChannel();
  RealtimeChannelConfig? lastOpts;

  FakeSupabaseClient()
    : super('https://example.supabase.co', 'public-anon-key');

  @override
  RealtimeChannel channel(
    String topic, {
    RealtimeChannelConfig opts = const RealtimeChannelConfig(),
  }) {
    lastOpts = opts;
    return _channel;
  }

  @override
  Future<String> removeChannel(RealtimeChannel channel) async => 'ok';
}

void main() {
  group('WebRtcSignalingService', () {
    test('konstruktor menerima configuration opsional tanpa throw', () {
      final client = FakeSupabaseClient();
      expect(() => WebRtcSignalingService(client), returnsNormally);
      expect(
        () => WebRtcSignalingService(
          client,
          configuration: {
            'iceServers': [
              {'urls': 'stun:stun.l.google.com:19302'},
            ],
          },
        ),
        returnsNormally,
      );
    });

    test('cleanUp idempoten dipanggil berkali-kali tanpa throw', () async {
      final client = FakeSupabaseClient();
      final service = WebRtcSignalingService(client);
      expect(() async => await service.cleanUp(), returnsNormally);
      expect(() async => await service.cleanUp(), returnsNormally);
      expect(() async => await service.cleanUp(), returnsNormally);
    });

    test('hangup idempoten tanpa throw saat dipanggil dua kali', () async {
      final client = FakeSupabaseClient();
      final service = WebRtcSignalingService(client);
      var hangupCalled = 0;
      service.onHangup = () => hangupCalled++;
      expect(() async => await service.hangup('user-1'), returnsNormally);
      expect(() async => await service.hangup('user-1'), returnsNormally);
    });

    test('assign dan clear callback tidak menyebabkan error', () {
      final client = FakeSupabaseClient();
      final service = WebRtcSignalingService(client);

      expect(() {
        service.onLocalStream = (_) {};
        service.onRemoteStream = (_) {};
        service.onCallStateChange = (_) {};
        service.onHangup = () {};
        service.onError = (_) {};
      }, returnsNormally);

      expect(() {
        service.onLocalStream = null;
        service.onRemoteStream = null;
        service.onCallStateChange = null;
        service.onHangup = null;
        service.onError = null;
      }, returnsNormally);
    });

    test('onError dipanggil saat error di-emit', () {
      final client = FakeSupabaseClient();
      final service = WebRtcSignalingService(client);
      Object? captured;
      service.onError = (e) => captured = e;
      service.onError?.call('tes-error');
      expect(captured, 'tes-error');
    });

    test('extractSignalType memulihkan tipe asli saat Supabase SDK menimpa type menjadi broadcast', () {
      // Kasus 1: Supabase SDK menimpa type = 'broadcast', signal_type = 'joined'
      expect(
        WebRtcSignalingService.extractSignalType({
          'type': 'broadcast',
          'signal_type': 'joined',
          'sender': 'user-1',
        }),
        'joined',
      );

      // Kasus 2: Sinyal offer, answer, candidate, device_ringing
      for (final sig in ['offer', 'answer', 'candidate', 'device_ringing', 'caller_ready', 'hangup']) {
        expect(
          WebRtcSignalingService.extractSignalType({
            'type': 'broadcast',
            'signal_type': sig,
          }),
          sig,
        );
      }

      // Kasus 3: Payload broadcast mentah tanpa signal_type menghasilkan null (tidak salah tangkap sebagai tipe sinyal)
      expect(
        WebRtcSignalingService.extractSignalType({
          'type': 'broadcast',
        }),
        isNull,
      );

      // Kasus 4: Fallback untuk pesan tanpa overwrite (type = 'offer' tanpa signal_type)
      expect(
        WebRtcSignalingService.extractSignalType({
          'type': 'offer',
        }),
        'offer',
      );

      // Kasus 5: Smart payload sniffing (lawan bicara masih versi lama / sinyal ter-overwrite SDK)
      expect(
        WebRtcSignalingService.extractSignalType({
          'type': 'broadcast',
          'data': {'type': 'offer', 'sdp': 'v=0...'},
        }),
        'offer',
      );

      expect(
        WebRtcSignalingService.extractSignalType({
          'type': 'broadcast',
          'data': {'type': 'answer', 'sdp': 'v=0...'},
        }),
        'answer',
      );

      expect(
        WebRtcSignalingService.extractSignalType({
          'type': 'broadcast',
          'data': {'candidate': 'candidate:1 1 UDP...', 'sdpMid': '0'},
        }),
        'candidate',
      );

      expect(
        WebRtcSignalingService.extractSignalType({
          'type': 'broadcast',
          'data': {'callId': 'call-123'},
        }),
        'device_ringing',
      );

      expect(
        WebRtcSignalingService.extractSignalType({
          'type': 'broadcast',
          'data': <String, dynamic>{},
        }),
        isNull,
      );
    });
  });

  group('Temuan #16 — Penempelan ulang stream video remote saat connected', () {
    test(
      'handleTrackEvent menyimpan remoteStream pada service dan meneruskannya ke onRemoteStream',
      () {
        final client = FakeSupabaseClient();
        final service = WebRtcSignalingService(client);
        final remoteTrack = _FakeMediaStreamTrack(id: 'v1', kind: 'video');
        final remoteStream = _FakeMediaStream(videoTracks: [remoteTrack]);
        MediaStream? received;
        service.onRemoteStream = (stream) => received = stream;

        service.handleTrackEvent(
          RTCTrackEvent(streams: [remoteStream], track: remoteTrack),
        );

        expect(service.remoteStream, same(remoteStream));
        expect(received, same(remoteStream));
      },
    );

    test(
      'reattachOnConnected menempelkan ulang renderer meski srcObject sudah terisi saat trek audio datang lebih dulu (Item A)',
      () {
        final attachment = CallRemoteStreamAttachment();
        final audioTrack = _FakeMediaStreamTrack(id: 'a1', kind: 'audio');
        final videoTrack = _FakeMediaStreamTrack(id: 'v1', kind: 'video');
        final stream = _FakeMediaStream(audioTracks: [audioTrack]);
        MediaStream? currentSrcObject;
        var attachCount = 0;

        void attach(MediaStream target) {
          attachCount++;
          currentSrcObject = target;
        }

        // Simulasikan onTrack audio tiba lebih awal ketika videoTracks masih kosong.
        final attachedInitially = attachment.handleRemoteStream(
          stream,
          canAttach: true,
          attach: attach,
        );
        expect(attachedInitially, isTrue);
        expect(attachCount, 1);
        expect(currentSrcObject, same(stream));

        // Simulasikan trek video bergabung ke stream yang sama sebelum/saat connected.
        stream.videoTracks.add(videoTrack);

        // Saat connected, renderer tetap ditempel ulang walau srcObject sudah non-null.
        final reattached = attachment.reattachOnConnected(
          isVideoCall: true,
          remoteRendererInitialized: true,
          signalingRemoteStream: stream,
          attach: attach,
        );
        expect(reattached, isTrue);
        expect(attachCount, 2);
        expect(currentSrcObject, same(stream));
      },
    );

    test(
      'handleRemoteStream menyimpan stream tertunda saat renderer belum siap dan menolak stream tanpa trek (Item B)',
      () {
        final attachment = CallRemoteStreamAttachment();
        final emptyStream = _FakeMediaStream();
        MediaStream? currentSrcObject;
        var attachCount = 0;

        void attach(MediaStream target) {
          attachCount++;
          currentSrcObject = target;
        }

        // Stream tanpa trek audio maupun video tetap ditolak.
        expect(
          attachment.handleRemoteStream(
            emptyStream,
            canAttach: true,
            attach: attach,
          ),
          isFalse,
        );
        expect(attachment.pendingRemoteStream, isNull);
        expect(attachCount, 0);

        // Saat renderer belum siap, stream valid disimpan (tidak dibuang).
        final videoTrack = _FakeMediaStreamTrack(id: 'v1', kind: 'video');
        final delayedStream = _FakeMediaStream(videoTracks: [videoTrack]);
        expect(
          attachment.handleRemoteStream(
            delayedStream,
            canAttach: false,
            attach: attach,
          ),
          isFalse,
        );
        expect(attachment.pendingRemoteStream, same(delayedStream));
        expect(attachCount, 0);

        // Flush saat siap menempel stream dan mengosongkan pendingRemoteStream.
        expect(
          attachment.flushPendingIfReady(canAttach: true, attach: attach),
          isTrue,
        );
        expect(attachCount, 1);
        expect(currentSrcObject, same(delayedStream));
        expect(attachment.pendingRemoteStream, isNull);

        // Simpan ulang tertunda lalu biarkan reattachOnConnected yang menempelkan.
        expect(
          attachment.handleRemoteStream(
            delayedStream,
            canAttach: false,
            attach: attach,
          ),
          isFalse,
        );
        expect(
          attachment.reattachOnConnected(
            isVideoCall: true,
            remoteRendererInitialized: true,
            signalingRemoteStream: null,
            attach: attach,
          ),
          isTrue,
        );
        expect(attachCount, 2);
        expect(attachment.pendingRemoteStream, isNull);
      },
    );

    test(
      'reattachOnConnected menunda dan mencatat log [CALL_CONNECT] bila stream belum punya trek video',
      () {
        final attachment = CallRemoteStreamAttachment();
        final audioOnlyStream = _FakeMediaStream(
          audioTracks: [_FakeMediaStreamTrack(id: 'a1', kind: 'audio')],
        );
        final logs = <String>[];
        var attachCount = 0;

        final reattached = attachment.reattachOnConnected(
          isVideoCall: true,
          remoteRendererInitialized: true,
          signalingRemoteStream: audioOnlyStream,
          attach: (_) => attachCount++,
          log: logs.add,
        );

        expect(reattached, isFalse);
        expect(attachCount, 0);
        expect(logs, hasLength(1));
        expect(logs.single, contains('[CALL_CONNECT]'));
      },
    );
  });
}

