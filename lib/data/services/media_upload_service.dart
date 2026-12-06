import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:mime/mime.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../core/constants/media_attachment_limits.dart';
import 'e2ee_service.dart';
import 'supabase_service.dart';

/// Exception dilempar saat pengguna membatalkan unggahan media yang sedang berjalan (C4).
class MediaUploadCancelledException implements Exception {
  final String message;

  const MediaUploadCancelledException([
    this.message = 'Pengunggahan media dibatalkan.',
  ]);

  @override
  String toString() => message;
}

/// Token pembatalan unggahan media yang dapat menghentikan transfer jaringan secara seketika (C4).
class MediaUploadCancelToken {
  bool _isCancelled = false;
  VoidCallback? _onAbort;

  bool get isCancelled => _isCancelled;

  /// Mendaftarkan callback pembatalan level transport (mis. `HttpClient.close(force: true)`).
  void registerAbort(VoidCallback onAbort) {
    if (_isCancelled) {
      onAbort();
      return;
    }
    _onAbort = onAbort;
  }

  /// Membatalkan unggahan dan menutup koneksi aktif bila sudah berjalan.
  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final abort = _onAbort;
    _onAbort = null;
    abort?.call();
  }
}

/// Service for uploading chat media to Supabase Storage.
/// Bucket name: 'chat-media' — must be created in Supabase dashboard (or via migration).
class MediaUploadService {
  final SupabaseClient _client;

  static const String chatMediaBucket = 'chat-media';

  /// Batas ukuran maksimal berkas keras di bucket Supabase Storage: 15 MB
  /// (untuk foto/dokumen batch, validator UI memakai batas ketat 10 MB/file & 20 MB/batch).
  static const int maxFileSizeBytes =
      MediaAttachmentLimits.serverBucketHardLimitBytes;

  MediaUploadService(this._client);

  /// Uploads [file] to chat-media bucket under [roomId] folder.
  /// Returns the public URL of the uploaded file.
  @Deprecated(
    'Gunakan uploadEncryptedChatMedia agar tidak ada byte plaintext di bucket chat-media (S-05).',
  )
  Future<String> uploadChatMedia(File file, String roomId) async {
    final length = await file.length();
    if (length > maxFileSizeBytes) {
      throw Exception('Ukuran berkas melebihi batas maksimal 15 MB.');
    }

    final mimeType = lookupMimeType(file.path) ?? 'application/octet-stream';
    final ext = _extensionFromFileOrMime(file.path, mimeType);
    final randomBlobId = const Uuid().v4();
    final storagePath = 'blobs/$randomBlobId$ext';

    final bytes = await file.readAsBytes();
    await _client.storage.from('chat-media').uploadBinary(
      storagePath,
      bytes,
      fileOptions: FileOptions(contentType: mimeType, upsert: false),
    );

    return _client.storage.from('chat-media').getPublicUrl(storagePath);
  }

  /// Uploads and encrypts [file] before storing it in Supabase Storage.
  /// Menghapus jejak metadata (roomId, userId, timestamp, dan ekstensi file)
  /// dengan menggunakan identifier acak 'blobs/{uuid}.bin'.
  /// Mendukung pembatalan di tengah transfer melalui [cancelToken] (C4).
  Future<({String url, String keyB64})> uploadEncryptedChatMedia(
    File file,
    String roomId, {
    MediaUploadCancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const MediaUploadCancelledException();
    }

    final length = await file.length();
    if (length > maxFileSizeBytes) {
      throw Exception('Ukuran berkas melebihi batas maksimal 15 MB.');
    }

    // Anonimisasi storage path: tidak memuat roomId, userId, timestamp, atau ekstensi asli
    final randomBlobId = const Uuid().v4();
    final storagePath = 'blobs/$randomBlobId.bin';

    // Baca byte asli file, lalu enkripsi & padding menggunakan E2EE
    final rawBytes = await file.readAsBytes();
    if (cancelToken?.isCancelled == true) {
      throw const MediaUploadCancelledException();
    }
    final encryptedResult = await E2eeService.instance.encryptMedia(rawBytes);
    if (cancelToken?.isCancelled == true) {
      throw const MediaUploadCancelledException();
    }

    if (cancelToken != null) {
      await _uploadBytesAbortable(
        storagePath: storagePath,
        bytes: encryptedResult.bytes,
        cancelToken: cancelToken,
      );
    } else {
      await _client.storage.from('chat-media').uploadBinary(
        storagePath,
        encryptedResult.bytes,
        fileOptions: const FileOptions(
          contentType: 'application/octet-stream',
          upsert: false,
        ),
      );
    }

    final publicUrl = _client.storage.from('chat-media').getPublicUrl(storagePath);
    if (cancelToken?.isCancelled == true) {
      await deleteMediaByUrl(publicUrl);
      throw const MediaUploadCancelledException();
    }
    return (url: publicUrl, keyB64: encryptedResult.keyB64);
  }

  Future<void> _uploadBytesAbortable({
    required String storagePath,
    required Uint8List bytes,
    required MediaUploadCancelToken cancelToken,
  }) async {
    final baseUrl = _client.storage.url.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$baseUrl/object/$chatMediaBucket/$storagePath');
    final httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);

    cancelToken.registerAbort(() {
      try {
        httpClient.close(force: true);
      } catch (_) {}
    });

    try {
      final request = await httpClient.postUrl(uri);
      _client.storage.headers.forEach((key, value) {
        request.headers.set(key, value);
      });
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      request.headers.set('x-upsert', 'false');
      request.contentLength = bytes.length;

      const chunkSize = 32768;
      for (var offset = 0; offset < bytes.length; offset += chunkSize) {
        if (cancelToken.isCancelled) {
          throw const MediaUploadCancelledException();
        }
        final end = (offset + chunkSize < bytes.length)
            ? offset + chunkSize
            : bytes.length;
        request.add(bytes.sublist(offset, end));
        await request.flush();
      }

      if (cancelToken.isCancelled) {
        throw const MediaUploadCancelledException();
      }

      final response = await request.close();
      if (cancelToken.isCancelled) {
        throw const MediaUploadCancelledException();
      }
      final body = await utf8.decodeStream(response);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception(
          'Gagal mengunggah media (${response.statusCode}): $body',
        );
      }
    } catch (e) {
      if (cancelToken.isCancelled || e is MediaUploadCancelledException) {
        throw const MediaUploadCancelledException();
      }
      rethrow;
    } finally {
      try {
        httpClient.close(force: false);
      } catch (_) {}
    }
  }

  /// Returns a signed URL valid for 7 days (for private buckets).
  Future<String> getSignedUrl(
    String storagePath, {
    int expiresInSeconds = 604800,
  }) async {
    return await _client.storage
        .from(chatMediaBucket)
        .createSignedUrl(storagePath, expiresInSeconds);
  }

  /// Mengekstrak path objek relatif di bucket `chat-media` dari URL publik,
  /// signed URL, atau URL authenticated storage. Mengembalikan `null` bila URL
  /// bukan berasal dari bucket `chat-media`.
  static String? extractChatMediaStoragePath(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final bucketIdx = segments.indexOf(chatMediaBucket);
    if (bucketIdx == -1 || bucketIdx >= segments.length - 1) {
      return null;
    }
    final storagePath = segments.sublist(bucketIdx + 1).join('/');
    return storagePath.isEmpty ? null : storagePath;
  }

  /// Mengunduh byte media secara terautentikasi via SDK Supabase Storage bila
  /// URL menunjuk bucket `chat-media` (aman untuk bucket private maupun public),
  /// dengan fallback `HttpClient` untuk URL eksternal lain.
  static Future<Uint8List?> downloadChatMediaBytes(
    String url, {
    SupabaseClient? client,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final storagePath = extractChatMediaStoragePath(url);
    if (storagePath != null) {
      final effectiveClient =
          client ?? (SupabaseService.isInitialized ? Supabase.instance.client : null);
      if (effectiveClient != null) {
        final bytes = await effectiveClient.storage
            .from(chatMediaBucket)
            .download(storagePath)
            .timeout(timeout);
        return bytes;
      }
    }

    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme) return null;

    final httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30);
    try {
      final request = await httpClient.getUrl(uri);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) return null;
      final chunks = await response.fold<List<int>>([], (a, b) => a..addAll(b));
      return Uint8List.fromList(chunks);
    } finally {
      httpClient.close(force: false);
    }
  }

  String _extensionFromFileOrMime(String filePath, String mimeType) {
    final dotIdx = filePath.lastIndexOf('.');
    if (dotIdx != -1 && dotIdx < filePath.length - 1) {
      final ext = filePath.substring(dotIdx).toLowerCase();
      if (!ext.contains(' ') && ext.length <= 10) {
        return ext;
      }
    }
    return _extensionFromMime(mimeType);
  }

  String _extensionFromMime(String mimeType) {
    if (mimeType.startsWith('image/jpeg')) { return '.jpg'; }
    if (mimeType.startsWith('image/png')) { return '.png'; }
    if (mimeType.startsWith('image/gif')) { return '.gif'; }
    if (mimeType.startsWith('image/webp')) { return '.webp'; }
    if (mimeType.startsWith('video/mp4')) { return '.mp4'; }
    if (mimeType.startsWith('audio/mpeg')) { return '.mp3'; }
    if (mimeType.startsWith('audio/aac')) { return '.aac'; }
    if (mimeType.startsWith('audio/wav')) { return '.wav'; }
    if (mimeType.startsWith('audio/m4a') ||
        mimeType.startsWith('audio/x-m4a')) { return '.m4a'; }
    if (mimeType.contains('pdf')) { return '.pdf'; }
    if (mimeType.contains('word') || mimeType.contains('document')) { return '.docx'; }
    if (mimeType.contains('excel') || mimeType.contains('sheet')) { return '.xlsx'; }
    if (mimeType.contains('presentation') || mimeType.contains('powerpoint')) { return '.pptx'; }
    if (mimeType.contains('text/plain')) { return '.txt'; }
    if (mimeType.contains('csv')) { return '.csv'; }
    if (mimeType.contains('zip')) { return '.zip'; }
    if (mimeType.contains('x-rar')) { return '.rar'; }
    if (mimeType.contains('7z')) { return '.7z'; }
    return '';
  }

  /// Deletes a file from chat-media bucket by its public URL.
  Future<void> deleteMediaByUrl(String publicUrl) async {
    try {
      final uri = Uri.parse(publicUrl);
      final pathSegments = uri.pathSegments;
      final bucketIdx = pathSegments.indexOf('chat-media');
      if (bucketIdx != -1 && bucketIdx < pathSegments.length - 1) {
        final storagePath = pathSegments.sublist(bucketIdx + 1).join('/');
        await _client.storage.from('chat-media').remove([storagePath]);
      }
    } catch (e) {
      // Log: file orphan di storage jika deletion gagal
      debugPrint('[MediaUploadService] deleteMediaByUrl gagal: $e');
    }
  }
}
