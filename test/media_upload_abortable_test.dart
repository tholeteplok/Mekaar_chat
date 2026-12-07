import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/services/media_upload_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _DirectHttpOverrides extends HttpOverrides {}

void main() {
  group('MediaUploadService abortable upload HTTP auth headers', () {
    test(
      'uploadEncryptedChatMedia dengan cancelToken menyertakan apikey, Authorization Bearer, dan metadata upload lalu berhasil HTTP 200',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async => server.close(force: true));

        String? capturedMethod;
        String? capturedPath;
        String? capturedApiKey;
        String? capturedAuthorization;
        String? capturedContentType;
        String? capturedUpsert;
        String? capturedCacheControl;
        final receivedBytes = <int>[];

        final serverSub = server.listen((request) async {
          capturedMethod = request.method;
          capturedPath = request.uri.path;
          capturedApiKey = request.headers.value('apikey');
          capturedAuthorization = request.headers.value('authorization');
          capturedContentType = request.headers.value(
            HttpHeaders.contentTypeHeader,
          );
          capturedUpsert = request.headers.value('x-upsert');
          capturedCacheControl = request.headers.value('cache-control');
          await for (final chunk in request) {
            receivedBytes.addAll(chunk);
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'Key': 'chat-media/blobs/mock.bin'}));
          await request.response.close();
        });
        addTearDown(serverSub.cancel);

        final tempDir = await Directory.systemTemp.createTemp(
          'mekaar_media_abortable_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final sampleFile = File('${tempDir.path}${Platform.pathSeparator}sample.bin');
        await sampleFile.writeAsBytes(
          Uint8List.fromList(List<int>.generate(256, (i) => i % 251)),
        );

        final client = SupabaseClient(
          'http://127.0.0.1:${server.port}',
          'test-anon-key-123',
        );
        addTearDown(() async => client.dispose());

        final service = MediaUploadService(client);
        final cancelToken = MediaUploadCancelToken();

        final result = await service.uploadEncryptedChatMedia(
          sampleFile,
          'room-test-1',
          cancelToken: cancelToken,
        );

        expect(capturedMethod, equals('POST'));
        expect(
          capturedPath,
          matches(RegExp(r'^/storage/v1/object/chat-media/blobs/[^/]+\.bin$')),
        );
        expect(capturedApiKey, equals('test-anon-key-123'));
        expect(capturedAuthorization, equals('Bearer test-anon-key-123'));
        expect(capturedContentType, equals('application/octet-stream'));
        expect(capturedUpsert, equals('false'));
        expect(capturedCacheControl, equals('3600'));
        expect(receivedBytes, isNotEmpty);
        expect(result.url, contains('/storage/v1/object/public/chat-media/blobs/'));
        expect(result.keyB64, isNotEmpty);
      }, _DirectHttpOverrides()),
    );

    test(
      'resolveAbortableUploadHeaders mempertahankan Authorization Bearer kustom sekaligus menyertakan apikey',
      () async {
        final client = SupabaseClient(
          'https://example.supabase.co',
          'anon-key-xyz',
          headers: {'Authorization': 'Bearer custom-user-jwt'},
        );
        addTearDown(() async => client.dispose());

        final service = MediaUploadService(client);
        final headers = await service.resolveAbortableUploadHeaders();

        expect(headers['Authorization'], equals('Bearer custom-user-jwt'));
        expect(headers['apikey'], equals('anon-key-xyz'));
        expect(headers[HttpHeaders.contentTypeHeader], equals('application/octet-stream'));
        expect(headers['x-upsert'], equals('false'));
        expect(headers['cache-control'], equals('3600'));
      },
    );

    test(
      'cancelToken.cancel() saat upload berjalan memutus koneksi dan melempar MediaUploadCancelledException',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async => server.close(force: true));

        final requestArrived = Completer<void>();
        final pendingResponses = <HttpResponse>[];

        final serverSub = server.listen((request) {
          pendingResponses.add(request.response);
          if (!requestArrived.isCompleted) {
            requestArrived.complete();
          }
        });
        addTearDown(() async {
          for (final res in pendingResponses) {
            try {
              await res.close();
            } catch (_) {}
          }
          await serverSub.cancel();
        });

        final tempDir = await Directory.systemTemp.createTemp(
          'mekaar_media_cancel_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final sampleFile = File('${tempDir.path}${Platform.pathSeparator}cancel.bin');
        await sampleFile.writeAsBytes(Uint8List(1024));

        final client = SupabaseClient(
          'http://127.0.0.1:${server.port}',
          'test-anon-key-cancel',
        );
        addTearDown(() async => client.dispose());

        final service = MediaUploadService(client);
        final cancelToken = MediaUploadCancelToken();

        final uploadFuture = service.uploadEncryptedChatMedia(
          sampleFile,
          'room-cancel-1',
          cancelToken: cancelToken,
        );
        final assertion = expectLater(
          uploadFuture,
          throwsA(isA<MediaUploadCancelledException>()),
        );

        await requestArrived.future.timeout(const Duration(seconds: 5));
        cancelToken.cancel();

        await assertion;
      }, _DirectHttpOverrides()),
    );
  });
}
