import 'dart:io';
import 'dart:typed_data';
import 'package:mime/mime.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../core/constants/media_attachment_limits.dart';
import 'e2ee_service.dart';
import 'supabase_service.dart';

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
  Future<({String url, String keyB64})> uploadEncryptedChatMedia(File file, String roomId) async {
    final length = await file.length();
    if (length > maxFileSizeBytes) {
      throw Exception('Ukuran berkas melebihi batas maksimal 15 MB.');
    }
    
    // Anonimisasi storage path: tidak memuat roomId, userId, timestamp, atau ekstensi asli
    final randomBlobId = const Uuid().v4();
    final storagePath = 'blobs/$randomBlobId.bin';

    // Baca byte asli file, lalu enkripsi & padding menggunakan E2EE
    final rawBytes = await file.readAsBytes();
    final encryptedResult = await E2eeService.instance.encryptMedia(rawBytes);

    await _client.storage.from('chat-media').uploadBinary(
      storagePath,
      encryptedResult.bytes,
      fileOptions: const FileOptions(contentType: 'application/octet-stream', upsert: false),
    );

    final publicUrl = _client.storage.from('chat-media').getPublicUrl(storagePath);
    return (url: publicUrl, keyB64: encryptedResult.keyB64);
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
      // ignore: avoid_print
      print('[MediaUploadService] deleteMediaByUrl gagal: $e');
    }
  }
}
