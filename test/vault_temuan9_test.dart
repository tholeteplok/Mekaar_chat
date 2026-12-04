import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/core/widgets/bubbles/bubble_media_helper.dart';
import 'package:mekaar_chat/core/widgets/bubbles/message_context_menu.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/data/models/vault_item.dart';
import 'package:mekaar_chat/data/services/aegis_memory_guard_service.dart';
import 'package:mekaar_chat/data/services/local_vault_database.dart';
import 'package:mekaar_chat/features/chat/providers/vault_provider.dart';

class _InMemoryVaultDatabase implements LocalVaultDatabase {
  final Map<String, VaultItem> _items = <String, VaultItem>{};

  @override
  Future<void> insertItem(VaultItem item) async {
    _items[item.id] = item;
  }

  @override
  Future<List<VaultItem>> getItems({
    VaultFileType? filter,
    String? query,
  }) async {
    return _items.values.where((item) {
      if (filter != null && item.fileType != filter) return false;
      if (query != null && query.trim().isNotEmpty) {
        final q = query.trim().toLowerCase();
        final inName = item.fileName.toLowerCase().contains(q);
        final inSender = (item.senderName ?? '').toLowerCase().contains(q);
        if (!inName && !inSender) return false;
      }
      return true;
    }).toList();
  }

  @override
  Future<VaultItem?> getItemById(String id) async => _items[id];

  @override
  Future<int> deleteItem(String id) async =>
      _items.remove(id) != null ? 1 : 0;

  @override
  Future<int> countItems({VaultFileType? filter}) async {
    if (filter == null) return _items.length;
    return _items.values.where((e) => e.fileType == filter).length;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Message _buildMessage({
  String id = 'msg-1',
  MessageType type = MessageType.image,
  String? mediaUrl = 'https://cdn.example.com/media/decrypted_payload.bin',
  String content = '{"key":"abc"}',
  bool isViewOnce = false,
  bool isDeleted = false,
  bool isSilentDeleted = false,
  DateTime? createdAt,
}) {
  final ts = createdAt ?? DateTime.utc(2026, 12, 2, 8, 23);
  return Message(
    id: id,
    roomId: 'room-1',
    senderId: 'sender-1',
    content: content,
    mediaUrl: mediaUrl,
    type: type,
    isViewOnce: isViewOnce,
    isDeleted: isDeleted,
    isSilentDeleted: isSilentDeleted,
    isEncrypted: true,
    createdAt: ts,
    updatedAt: ts,
  );
}

Message _buildDocumentMessage({
  String id = 'doc-1',
  required String fileName,
  String? mimeType = 'application/pdf',
  String? mediaUrl = 'https://cdn.example.com/files/blob.bin',
  bool isViewOnce = false,
  bool isDeleted = false,
}) {
  return _buildMessage(
    id: id,
    type: MessageType.file,
    mediaUrl: mediaUrl,
    isViewOnce: isViewOnce,
    isDeleted: isDeleted,
    content: jsonEncode({
      'key': 'file-key',
      'file_name': fileName,
      'file_size': 1024,
      'mime_type': ?mimeType,
    }),
  );
}

void main() {
  group('Temuan #9 — Item D: Predikat Kelayakan Simpan ke Brankas', () {
    test('Foto biasa dan GIF lampiran foto layak, stiker dan GIF keyboard ditolak', () {
      final regularPhoto = _buildMessage(type: MessageType.image);
      final regularGifPhoto = _buildMessage(
        type: MessageType.image,
        mediaUrl: 'https://cdn.example.com/media/animasi.gif',
        content: '{"key":"abc","caption":"lucu"}',
      );
      final sticker = _buildMessage(
        type: MessageType.image,
        content: '{"key":"abc","kind":"sticker"}',
      );
      final keyboardGif = _buildMessage(
        type: MessageType.image,
        content: '{"key":"abc","kind":"gif"}',
      );
      final gboardSticker = _buildMessage(
        type: MessageType.image,
        mediaUrl: 'https://cdn.example.com/media/gboard_123.png',
      );

      expect(isMessageEligibleForVault(regularPhoto), isTrue);
      expect(isMessageEligibleForVault(regularGifPhoto), isTrue);
      expect(isMessageEligibleForVault(sticker), isFalse);
      expect(isMessageEligibleForVault(keyboardGif), isFalse);
      expect(isMessageEligibleForVault(gboardSticker), isFalse);
    });

    test('Video dan suara layak, tetapi media sekali-lihat (isViewOnce) ditolak', () {
      final video = _buildMessage(type: MessageType.video);
      final voice = _buildMessage(type: MessageType.voice);
      final viewOncePhoto = _buildMessage(
        type: MessageType.image,
        isViewOnce: true,
      );
      final viewOnceVideo = _buildMessage(
        type: MessageType.video,
        isViewOnce: true,
      );

      expect(isMessageEligibleForVault(video), isTrue);
      expect(isMessageEligibleForVault(voice), isTrue);
      expect(isMessageEligibleForVault(viewOncePhoto), isFalse);
      expect(isMessageEligibleForVault(viewOnceVideo), isFalse);
    });

    test('Pesan terhapus, tanpa mediaUrl, teks, dan lokasi ditolak', () {
      expect(
        isMessageEligibleForVault(
          _buildMessage(type: MessageType.image, isDeleted: true),
        ),
        isFalse,
      );
      expect(
        isMessageEligibleForVault(
          _buildMessage(type: MessageType.image, isSilentDeleted: true),
        ),
        isFalse,
      );
      expect(
        isMessageEligibleForVault(
          _buildMessage(type: MessageType.image, mediaUrl: ''),
        ),
        isFalse,
      );
      expect(
        isMessageEligibleForVault(
          _buildMessage(type: MessageType.text, content: 'Halo'),
        ),
        isFalse,
      );
      expect(
        isMessageEligibleForVault(
          _buildMessage(type: MessageType.location, content: '{}'),
        ),
        isFalse,
      );
    });

    test('Dokumen hanya layak untuk ekstensi umum dan ODF yang diizinkan', () {
      const allowedNames = [
        'kontrak.pdf',
        'RINGKASAN.PDF',
        'surat.doc',
        'laporan.docx',
        'neraca.xls',
        'anggaran.xlsx',
        'deck.ppt',
        'presentasi.pptx',
        'catatan.txt',
        'readme.md',
        'data.csv',
        'naskah.rtf',
        'arsip.zip',
        'dokumen.odt',
        'tabel.ods',
        'salindia.odp',
      ];
      for (final name in allowedNames) {
        expect(
          isMessageEligibleForVault(_buildDocumentMessage(fileName: name)),
          isTrue,
          reason: '$name seharusnya layak disimpan ke Brankas',
        );
      }

      const disallowedNames = [
        'installer.apk',
        'payload.exe',
        'decrypted_1234.bin',
        'script.sh',
        'tanpaekstensi',
      ];
      for (final name in disallowedNames) {
        expect(
          isMessageEligibleForVault(_buildDocumentMessage(fileName: name)),
          isFalse,
          reason: '$name seharusnya TIDAK layak disimpan ke Brankas',
        );
      }
    });
  });

  group('Temuan #9 — Item A & Klasifikasi Vault', () {
    late Directory tempVaultDir;
    late Directory sourceCacheDir;
    late _InMemoryVaultDatabase fakeDb;
    late VaultRepository repo;
    late BigInt vaultKeySlotId;

    setUp(() async {
      tempVaultDir = await Directory.systemTemp.createTemp('mekaar_vault_t9_');
      sourceCacheDir =
          await Directory.systemTemp.createTemp('mekaar_cache_t9_');
      fakeDb = _InMemoryVaultDatabase();
      repo = VaultRepository(fakeDb, vaultDir: tempVaultDir);
      vaultKeySlotId = await AegisMemoryGuardService.instance.storeKey(
        List<int>.filled(32, 7),
      );
    });

    tearDown(() async {
      await AegisMemoryGuardService.instance.zeroizeKey(vaultKeySlotId);
      if (await tempVaultDir.exists()) {
        await tempVaultDir.delete(recursive: true);
      }
      if (await sourceCacheDir.exists()) {
        await sourceCacheDir.delete(recursive: true);
      }
    });

    test('Menyimpan cache decrypted_<uuid>.bin menghasilkan nama & tipe kanonis', () async {
      final savedAt = DateTime.parse('2026-12-02T15:23:00+07:00');
      final binPhoto = File('${sourceCacheDir.path}/decrypted_uuid-foto.bin')
        ..writeAsBytesSync([1, 2, 3]);
      final binVideo = File('${sourceCacheDir.path}/decrypted_uuid-video.bin')
        ..writeAsBytesSync([4, 5, 6]);
      final binVoice = File('${sourceCacheDir.path}/decrypted_uuid-voice.bin')
        ..writeAsBytesSync([7, 8, 9]);
      final binPdf = File('${sourceCacheDir.path}/decrypted_uuid-pdf.bin')
        ..writeAsBytesSync([10, 11, 12]);

      final photoMsg = _buildMessage(id: 'm-foto', type: MessageType.image);
      final photoMeta = resolveVaultMetadataForMessage(
        photoMsg,
        senderName: 'Mika',
        savedAt: savedAt,
      );
      final photoItem = await repo.saveMediaToVault(
        sourceFile: binPhoto,
        originalMessageId: photoMsg.id,
        customFileName: photoMeta.fileName,
        fileType: photoMeta.fileType,
        mimeType: photoMeta.mimeType,
        senderName: 'Mika',
        keySlotId: vaultKeySlotId,
      );
      expect(photoItem.fileType, VaultFileType.image);
      expect(photoItem.mimeType, 'image/jpeg');
      expect(photoItem.fileName.startsWith('decrypted_'), isFalse);
      expect(photoItem.fileName.startsWith('Foto dari Mika — '), isTrue);
      expect(photoItem.fileName.endsWith('.jpg'), isTrue);

      final videoMsg = _buildMessage(id: 'm-video', type: MessageType.video);
      final videoMeta = resolveVaultMetadataForMessage(
        videoMsg,
        senderName: 'Mika',
        savedAt: savedAt,
      );
      final videoItem = await repo.saveMediaToVault(
        sourceFile: binVideo,
        originalMessageId: videoMsg.id,
        customFileName: videoMeta.fileName,
        fileType: videoMeta.fileType,
        mimeType: videoMeta.mimeType,
        senderName: 'Mika',
        keySlotId: vaultKeySlotId,
      );
      expect(videoItem.fileType, VaultFileType.video);
      expect(videoItem.mimeType, 'video/mp4');
      expect(videoItem.fileName.startsWith('Video dari Mika — '), isTrue);
      expect(videoItem.fileName.endsWith('.mp4'), isTrue);

      final voiceMsg = _buildMessage(id: 'm-voice', type: MessageType.voice);
      final voiceMeta = resolveVaultMetadataForMessage(
        voiceMsg,
        senderName: 'Mika',
        savedAt: savedAt,
      );
      final voiceItem = await repo.saveMediaToVault(
        sourceFile: binVoice,
        originalMessageId: voiceMsg.id,
        customFileName: voiceMeta.fileName,
        fileType: voiceMeta.fileType,
        mimeType: voiceMeta.mimeType,
        senderName: 'Mika',
        keySlotId: vaultKeySlotId,
      );
      expect(voiceItem.fileType, VaultFileType.audio);
      expect(voiceItem.mimeType, 'audio/mp4');
      expect(
        voiceItem.fileName.startsWith('Rekaman Suara dari Mika — '),
        isTrue,
      );
      expect(voiceItem.fileName.endsWith('.m4a'), isTrue);

      final pdfMsg = _buildDocumentMessage(
        id: 'm-pdf',
        fileName: 'Kontrak Kerja 2026.pdf',
        mimeType: 'application/pdf',
      );
      final pdfMeta = resolveVaultMetadataForMessage(
        pdfMsg,
        senderName: 'Mika',
        savedAt: savedAt,
      );
      final pdfItem = await repo.saveMediaToVault(
        sourceFile: binPdf,
        originalMessageId: pdfMsg.id,
        customFileName: pdfMeta.fileName,
        fileType: pdfMeta.fileType,
        mimeType: pdfMeta.mimeType,
        senderName: 'Mika',
        keySlotId: vaultKeySlotId,
      );
      expect(pdfItem.fileType, VaultFileType.document);
      expect(pdfItem.mimeType, 'application/pdf');
      expect(pdfItem.fileName, 'Kontrak Kerja 2026.pdf');
    });

    test('VaultFileType mengenali dokumen tambahan dan berkas tanpa titik', () {
      expect(VaultFileType.fromFileNameOrMime('catatan.md'), VaultFileType.document);
      expect(VaultFileType.fromFileNameOrMime('naskah.rtf'), VaultFileType.document);
      expect(VaultFileType.fromFileNameOrMime('paket.zip'), VaultFileType.other);
      expect(VaultFileType.fromFileNameOrMime('teks.odt'), VaultFileType.document);
      expect(VaultFileType.fromFileNameOrMime('lembar.ods'), VaultFileType.document);
      expect(VaultFileType.fromFileNameOrMime('presentasi.odp'), VaultFileType.document);
      final zipMeta = resolveVaultMetadataForMessage(
        _buildDocumentMessage(fileName: 'paket.zip', mimeType: null),
        senderName: 'Mika',
        savedAt: DateTime.parse('2026-12-02T15:23:00+07:00'),
      );
      expect(zipMeta.fileType, VaultFileType.document);
      expect(zipMeta.mimeType, 'application/zip');
      expect(VaultFileType.fromFileNameOrMime('berkasTanpaEkstensi'), VaultFileType.other);
      expect(
        VaultFileType.inferMimeType('berkasTanpaEkstensi', fallbackType: VaultFileType.image),
        'image/jpeg',
      );
    });
  });

  group('Temuan #9 — Item C: Perbaikan Lazy Item Lama decrypted_*', () {
    test('Memperbaiki record decrypted_* dari pesan asal tanpa mengubah localPath atau item normal', () async {
      final fakeDb = _InMemoryVaultDatabase();
      final repo = VaultRepository(fakeDb);
      final savedAt = DateTime.parse('2026-12-02T15:23:00+07:00');

      final legacyPhotoItem = VaultItem(
        id: 'v-1',
        originalMessageId: 'orig-photo',
        fileName: 'decrypted_aaaa.bin',
        fileType: VaultFileType.other,
        localPath: '/data/vault/111_decrypted_aaaa.bin.aegis',
        fileSizeBytes: 2048,
        senderName: 'Mika',
        savedAt: savedAt,
      );
      final legacyPdfItem = VaultItem(
        id: 'v-2',
        originalMessageId: 'orig-pdf',
        fileName: 'decrypted_bbbb.bin',
        fileType: VaultFileType.other,
        localPath: '/data/vault/222_decrypted_bbbb.bin.aegis',
        fileSizeBytes: 4096,
        senderName: 'Mika',
        savedAt: savedAt,
      );
      final orphanLegacyItem = VaultItem(
        id: 'v-3',
        originalMessageId: 'missing-msg',
        fileName: 'decrypted_cccc.bin',
        fileType: VaultFileType.other,
        localPath: '/data/vault/333_decrypted_cccc.bin.aegis',
        fileSizeBytes: 512,
        senderName: 'Anonim',
        savedAt: savedAt,
      );
      final normalItem = VaultItem(
        id: 'v-4',
        originalMessageId: 'orig-normal',
        fileName: 'Foto Biasa.jpg',
        fileType: VaultFileType.image,
        localPath: '/data/vault/444_Foto Biasa.jpg.aegis',
        fileSizeBytes: 1024,
        mimeType: 'image/jpeg',
        senderName: 'Budi',
        savedAt: savedAt,
      );

      await fakeDb.insertItem(legacyPhotoItem);
      await fakeDb.insertItem(legacyPdfItem);
      await fakeDb.insertItem(orphanLegacyItem);
      await fakeDb.insertItem(normalItem);

      final lookupMap = <String, Message>{
        'orig-photo': _buildMessage(id: 'orig-photo', type: MessageType.image),
        'orig-pdf': _buildDocumentMessage(
          id: 'orig-pdf',
          fileName: 'Proposal Keamanan.pdf',
          mimeType: 'application/pdf',
        ),
      };

      final repairedCount = await repo.repairLegacyDecryptedItems(
        messageLookup: (id) async => lookupMap[id],
      );

      expect(repairedCount, 2);

      final updatedPhoto = await fakeDb.getItemById('v-1');
      expect(updatedPhoto, isNotNull);
      expect(updatedPhoto!.fileType, VaultFileType.image);
      expect(updatedPhoto.mimeType, 'image/jpeg');
      expect(updatedPhoto.fileName.startsWith('Foto dari Mika — '), isTrue);
      expect(updatedPhoto.fileName.endsWith('.jpg'), isTrue);
      expect(updatedPhoto.localPath, legacyPhotoItem.localPath);

      final updatedPdf = await fakeDb.getItemById('v-2');
      expect(updatedPdf, isNotNull);
      expect(updatedPdf!.fileType, VaultFileType.document);
      expect(updatedPdf.mimeType, 'application/pdf');
      expect(updatedPdf.fileName, 'Proposal Keamanan.pdf');
      expect(updatedPdf.localPath, legacyPdfItem.localPath);

      final untouchedOrphan = await fakeDb.getItemById('v-3');
      expect(untouchedOrphan!.fileName, 'decrypted_cccc.bin');

      final untouchedNormal = await fakeDb.getItemById('v-4');
      expect(untouchedNormal!.fileName, 'Foto Biasa.jpg');
    });
  });

  group('Temuan #9 — Widget Guard: MessageContextMenu', () {
    Future<void> pumpMenu(WidgetTester tester, Message msg) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageContextMenu(
                message: msg,
                isMe: false,
                canDelete: false,
                canEdit: false,
                canForward: true,
                onSaveToVault: (_) {},
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('Stiker, media viewOnce, dan .apk tidak menampilkan Simpan ke Brankas', (tester) async {
      await pumpMenu(
        tester,
        _buildMessage(
          type: MessageType.image,
          content: '{"key":"k","kind":"sticker"}',
        ),
      );
      expect(find.text('Simpan ke Brankas'), findsNothing);

      await pumpMenu(
        tester,
        _buildMessage(type: MessageType.image, isViewOnce: true),
      );
      expect(find.text('Simpan ke Brankas'), findsNothing);

      await pumpMenu(
        tester,
        _buildDocumentMessage(fileName: 'aplikasi.apk'),
      );
      expect(find.text('Simpan ke Brankas'), findsNothing);
    });

    testWidgets('Foto biasa dan dokumen .pdf menampilkan Simpan ke Brankas', (tester) async {
      await pumpMenu(
        tester,
        _buildMessage(type: MessageType.image),
      );
      expect(find.text('Simpan ke Brankas'), findsOneWidget);

      await pumpMenu(
        tester,
        _buildDocumentMessage(fileName: 'surat.pdf'),
      );
      expect(find.text('Simpan ke Brankas'), findsOneWidget);
    });
  });
}
