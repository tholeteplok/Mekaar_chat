import 'package:flutter_test/flutter_test.dart';

import 'package:mekaar_chat/core/widgets/bubbles/bubble_media_helper.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/data/services/media_upload_service.dart';

void main() {
  group('S-05 — Privatisasi Bucket chat-media & Enkripsi Penuh', () {
    test('extractChatMediaStoragePath mengekstrak path objek untuk berbagai format URL chat-media', () {
      expect(
        MediaUploadService.extractChatMediaStoragePath(
          'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/abc-123.bin',
        ),
        'blobs/abc-123.bin',
      );
      expect(
        MediaUploadService.extractChatMediaStoragePath(
          'https://example.supabase.co/storage/v1/object/sign/chat-media/blobs/abc-123.bin?token=signed-jwt',
        ),
        'blobs/abc-123.bin',
      );
      expect(
        MediaUploadService.extractChatMediaStoragePath(
          'https://example.supabase.co/storage/v1/object/authenticated/chat-media/folder/file.jpg',
        ),
        'folder/file.jpg',
      );
      expect(
        MediaUploadService.extractChatMediaStoragePath(
          'https://example.supabase.co/storage/v1/object/public/avatars/user-1/avatar.png',
        ),
        isNull,
      );
      expect(
        MediaUploadService.extractChatMediaStoragePath(
          'https://cdn.example.com/media/photo.png',
        ),
        isNull,
      );
      expect(MediaUploadService.extractChatMediaStoragePath('   '), isNull);
    });

    test('parseMediaPayload mengekstrak key media pada room non-E2EE dan tidak menganggap teks voice lama sebagai kunci', () {
      final now = DateTime.utc(2026, 12, 3, 1, 0, 0);

      final legacyRoomEncryptedMedia = Message(
        id: 'm1',
        roomId: 'r1',
        senderId: 'u1',
        type: MessageType.image,
        isEncrypted: false,
        content: '{"key":"abc123==","caption":"foto"}',
        mediaUrl:
            'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/file.bin',
        createdAt: now,
        updatedAt: now,
      );
      final parsedEncrypted = parseMediaPayload(legacyRoomEncryptedMedia);
      expect(parsedEncrypted.fileKeyB64, 'abc123==');
      expect(parsedEncrypted.caption, 'foto');

      final legacyPlainVoice = Message(
        id: 'm2',
        roomId: 'r1',
        senderId: 'u1',
        type: MessageType.voice,
        isEncrypted: false,
        content: '🎤 Pesan Suara',
        mediaUrl:
            'https://example.supabase.co/storage/v1/object/public/chat-media/blobs/voice.m4a',
        createdAt: now,
        updatedAt: now,
      );
      final parsedPlainVoice = parseMediaPayload(legacyPlainVoice);
      expect(parsedPlainVoice.fileKeyB64, '');
      expect(parsedPlainVoice.caption, '🎤 Pesan Suara');
    });
  });
}
