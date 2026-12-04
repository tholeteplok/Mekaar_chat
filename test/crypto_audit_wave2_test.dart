import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/models/group_skdm_models.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/data/repositories/chat_repository.dart';
import 'package:mekaar_chat/data/services/aegis_memory_guard_service.dart';
import 'package:mekaar_chat/data/services/aegis_stream_cipher_service.dart';
import 'package:mekaar_chat/data/services/group_e2ee_service.dart';
import 'package:mekaar_chat/data/services/group_key_distribution_service.dart';
import 'package:mekaar_chat/data/services/group_sender_key_store.dart';

class _FakeChatRepo extends Fake implements ChatRepository {
  @override
  Future<Message> sendMessage(
    String roomId,
    String content, {
    String? mediaUrl,
    MessageType type = MessageType.text,
    bool isViewOnce = false,
    String? replyToId,
    DateTime? autoDeleteAt,
    bool isGroup = false,
    bool isForwarded = false,
  }) async {
    final now = DateTime.now().toUtc();
    return Message(
      id: 'ctrl_msg_1',
      roomId: roomId,
      senderId: 'alice',
      content: content,
      type: type,
      createdAt: now,
      updatedAt: now,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Audit Kriptografi Gelombang 2 — K-06 Stream Anti-Truncation & Cleanup', () {
    late Directory tempDir;
    late BigInt keySlotId;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('mekaar_k06_wave2_');
      keySlotId = await AegisMemoryGuardService.instance.storeKey(
        List<int>.filled(32, 0x42),
      );
    });

    tearDown(() async {
      await AegisMemoryGuardService.instance.zeroizeKey(keySlotId);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'K-06: berkas .aegis 70 KB yang dipotong tepat di batas chunk 64 KB ditolak dan tidak menyisakan file tujuan',
      () async {
        final rawFile = File('${tempDir.path}/multi_chunk.bin');
        final encFile = File('${tempDir.path}/multi_chunk.aegis');
        final decFile = File('${tempDir.path}/multi_chunk.dec');

        await rawFile.writeAsBytes(List<int>.filled(70 * 1024, 0x5A));
        await AegisStreamCipherService.instance.encryptFileStream(
          srcPath: rawFile.path,
          dstPath: encFile.path,
          keySlotId: keySlotId,
        );

        // 21B header + 4B len + 1B is_last + (64KB + 16B MAC tag)
        final fullBytes = await encFile.readAsBytes();
        const firstChunkEnd = 21 + 4 + 1 + (64 * 1024) + 16;
        expect(fullBytes.length, greaterThan(firstChunkEnd));

        final truncatedFile = File('${tempDir.path}/truncated.aegis');
        await truncatedFile.writeAsBytes(fullBytes.sublist(0, firstChunkEnd));

        await expectLater(
          () => AegisStreamCipherService.instance.decryptFileStream(
            srcPath: truncatedFile.path,
            dstPath: decFile.path,
            keySlotId: keySlotId,
          ),
          throwsA(isA<FormatException>()),
        );
        expect(await decFile.exists(), isFalse);
      },
    );

    test(
      'K-06: kegagalan MAC pada chunk ke-2 menghapus file tujuan & file sementara decryptToTempFile',
      () async {
        final tempSubDir = Directory('${tempDir.path}/tmp_sandbox');
        await tempSubDir.create(recursive: true);

        const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathChannel, (call) async {
          if (call.method == 'getTemporaryDirectory') {
            return tempSubDir.path;
          }
          return tempDir.path;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(pathChannel, null);
        });

        final rawFile = File('${tempDir.path}/large_mac.bin');
        final encFile = File('${tempDir.path}/large_mac.aegis');
        final decFile = File('${tempDir.path}/large_mac.dec');

        await rawFile.writeAsBytes(List<int>.filled(70 * 1024, 0x33));
        await AegisStreamCipherService.instance.encryptFileStream(
          srcPath: rawFile.path,
          dstPath: encFile.path,
          keySlotId: keySlotId,
        );

        final tampered = (await encFile.readAsBytes()).toList();
        tampered[tampered.length - 1] ^= 0xFF;
        await encFile.writeAsBytes(tampered);

        await expectLater(
          () => AegisStreamCipherService.instance.decryptFileStream(
            srcPath: encFile.path,
            dstPath: decFile.path,
            keySlotId: keySlotId,
          ),
          throwsA(anything),
        );
        expect(await decFile.exists(), isFalse);

        await expectLater(
          () => AegisStreamCipherService.instance.decryptToTempFile(
            encryptedPath: encFile.path,
            keySlotId: keySlotId,
            fileExtension: 'bin',
          ),
          throwsA(anything),
        );
        expect(tempSubDir.listSync(), isEmpty);
      },
    );

    test(
      'K-06: byte tambahan setelah chunk is_last=1 ditolak oleh decoder',
      () async {
        final rawFile = File('${tempDir.path}/single.bin');
        final encFile = File('${tempDir.path}/single.aegis');
        final decFile = File('${tempDir.path}/single.dec');

        await rawFile.writeAsString('Payload tunggal valid');
        await AegisStreamCipherService.instance.encryptFileStream(
          srcPath: rawFile.path,
          dstPath: encFile.path,
          keySlotId: keySlotId,
        );

        final withTrailing = (await encFile.readAsBytes()).toList()..add(0x99);
        await encFile.writeAsBytes(withTrailing);

        await expectLater(
          () => AegisStreamCipherService.instance.decryptFileStream(
            srcPath: encFile.path,
            dstPath: decFile.path,
            keySlotId: keySlotId,
          ),
          throwsA(isA<FormatException>()),
        );
        expect(await decFile.exists(), isFalse);
      },
    );
  });

  group('Audit Kriptografi Gelombang 2 — K-07 Keanggotaan & Kesegaran SKDM', () {
    const groupId = 'grp_k07_001';
    const aliceId = 'alice_k07';
    const bobId = 'bob_k07';

    late Ed25519 ed;
    late SimpleKeyPair aliceIdentityKp;
    late String aliceIdentityPubB64;
    late InMemorySenderKeyStore bobStore;
    late GroupE2eeService aliceE2ee;
    late GroupE2eeService bobE2ee;

    setUp(() async {
      ed = Ed25519();
      aliceIdentityKp = await ed.newKeyPairFromSeed(List<int>.filled(32, 19));
      aliceIdentityPubB64 = base64Encode(
        (await aliceIdentityKp.extractPublicKey()).bytes,
      );
      bobStore = InMemorySenderKeyStore();
      aliceE2ee = GroupE2eeService(
        store: InMemorySenderKeyStore(),
        initialIdentityKeyPair: aliceIdentityKp,
      );
      bobE2ee = GroupE2eeService(
        store: bobStore,
        initialIdentityKeyPair: await ed.newKeyPairFromSeed(
          List<int>.filled(32, 23),
        ),
      );
    });

    Future<SenderKeyDistributionMessage> buildSkdmAt({
      required DateTime createdAt,
    }) async {
      final record = await aliceE2ee.generateSenderKey(groupId, keyId: 1);
      final canonical = SenderKeyDistributionMessage.buildCanonicalPayload(
        groupId: record.groupId,
        senderId: aliceId,
        keyId: record.keyId,
        counter: record.counter,
        chainKeyB64: base64Encode(record.chainKey),
        signingPubKeyB64: base64Encode(record.signingPublicKeyBytes),
        isoTime: createdAt.toUtc().toIso8601String(),
      );
      final sig = await ed.sign(
        utf8.encode(canonical),
        keyPair: aliceIdentityKp,
      );
      return SenderKeyDistributionMessage(
        version: SenderKeyDistributionMessage.currentVersion,
        groupId: record.groupId,
        senderId: aliceId,
        keyId: record.keyId,
        counter: record.counter,
        chainKey: record.chainKey,
        signingPublicKeyBytes: record.signingPublicKeyBytes,
        createdAt: createdAt.toUtc(),
        signatureB64: base64Encode(sig.bytes),
      );
    }

    test(
      'K-07: menolak SKDM bila pengirim atau penerima bukan anggota aktif grup (termasuk lewat handleIncomingSystemControlMessage)',
      () async {
        var allowMember = false;
        final bobDist = GroupKeyDistributionService(
          groupE2eeService: bobE2ee,
          chatRepository: _FakeChatRepo(),
          senderKeyStore: bobStore,
          identityKeyResolver: (id) async =>
              id == aliceId ? aliceIdentityPubB64 : null,
          membershipVerifier: (_, _, _) async => allowMember,
        );

        final skdm = await buildSkdmAt(createdAt: DateTime.now().toUtc());

        // Ditolak lewat verifyAndProcessSkdm dengan currentUserId
        expect(
          await bobDist.verifyAndProcessSkdm(
            skdm,
            expectedSenderId: aliceId,
            currentUserId: bobId,
          ),
          isFalse,
        );
        expect(await bobStore.getSenderState(groupId, aliceId, 1), isNull);

        // Ditolak pula lewat handleIncomingSystemControlMessage
        final rawControl = jsonEncode({
          'type': GroupKeyDistributionService.controlTypeSkdm,
          'payload': skdm.toJson(),
        });
        expect(
          await bobDist.handleIncomingSystemControlMessage(
            rawContent: rawControl,
            senderId: aliceId,
            currentUserId: bobId,
          ),
          isFalse,
        );
        expect(await bobStore.getSenderState(groupId, aliceId, 1), isNull);

        // Diterima ketika kedua pihak adalah anggota aktif grup
        allowMember = true;
        expect(
          await bobDist.handleIncomingSystemControlMessage(
            rawContent: rawControl,
            senderId: aliceId,
            currentUserId: bobId,
          ),
          isTrue,
        );
        expect(await bobStore.getSenderState(groupId, aliceId, 1), isNotNull);
      },
    );

    test(
      'K-07: menolak SKDM kedaluwarsa (> 30 hari) dan future clock skew (> 5 menit), menerima SKDM segar',
      () async {
        final fixedNow = DateTime.parse('2026-12-04T12:00:00Z');
        final bobDist = GroupKeyDistributionService(
          groupE2eeService: bobE2ee,
          chatRepository: _FakeChatRepo(),
          senderKeyStore: bobStore,
          identityKeyResolver: (id) async =>
              id == aliceId ? aliceIdentityPubB64 : null,
          membershipVerifier: (_, _, _) async => true,
        );

        final expiredSkdm = await buildSkdmAt(
          createdAt: fixedNow.subtract(const Duration(days: 31)),
        );
        expect(
          await bobDist.verifyAndProcessSkdm(
            expiredSkdm,
            expectedSenderId: aliceId,
            currentUserId: bobId,
            now: fixedNow,
          ),
          isFalse,
        );

        final futureSkdm = await buildSkdmAt(
          createdAt: fixedNow.add(const Duration(minutes: 6)),
        );
        expect(
          await bobDist.verifyAndProcessSkdm(
            futureSkdm,
            expectedSenderId: aliceId,
            currentUserId: bobId,
            now: fixedNow,
          ),
          isFalse,
        );
        expect(await bobStore.getSenderState(groupId, aliceId, 1), isNull);

        final freshSkdm = await buildSkdmAt(
          createdAt: fixedNow.subtract(const Duration(days: 5)),
        );
        expect(
          await bobDist.verifyAndProcessSkdm(
            freshSkdm,
            expectedSenderId: aliceId,
            currentUserId: bobId,
            now: fixedNow,
          ),
          isTrue,
        );
        expect(await bobStore.getSenderState(groupId, aliceId, 1), isNotNull);
      },
    );
  });
}
