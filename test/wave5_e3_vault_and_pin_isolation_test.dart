import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/core/storage/mekaar_secure_storage.dart';
import 'package:mekaar_chat/data/repositories/auth_repository.dart';
import 'package:mekaar_chat/data/services/database_key_service.dart';
import 'package:mekaar_chat/data/services/local_vault_database.dart';
import 'package:mekaar_chat/data/services/supabase_service.dart';
import 'package:mekaar_chat/features/chat/providers/vault_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _InMemoryVaultDb extends Fake implements Database {
  final List<Map<String, Object?>> rows;
  _InMemoryVaultDb(this.rows);

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    return rows.map((r) => Map<String, Object?>.from(r)).toList();
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    var count = 0;
    final targetId = (where == 'id = ?' && whereArgs != null && whereArgs.isNotEmpty)
        ? whereArgs.first
        : null;
    for (final r in rows) {
      if (targetId == null || r['id'] == targetId) {
        r.addAll(values);
        count++;
      }
    }
    return count;
  }
}

class _FakeSupabaseService extends Fake implements SupabaseService {
  final String _uid;
  _FakeSupabaseService(this._uid);

  @override
  String? get currentUserId => _uid;

  @override
  User? get currentUser => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Eksekusi Gelombang 5 (T-E3-3 & T-E3-4) — Isolasi PIN, Vault Legacy & Wipe Per-UID', () {
    test('T-E3-3: Login akun B pasca upgrade (last_local_auth_user_id kosong & ada bukti akun A) TIDAK mewarisi PIN atau vault pinless A', () async {
      FlutterSecureStorage.setMockInitialValues({
        'pin_hash': 'saltA:hashA',
        'duress_pin_hash': 'saltD:hashD',
        'e2ee_identity_private_v1_uidA': 'privA',
        'vault_pinless_master_unlock_v1': '{"db_key":"legacy","aegis_key_b64":"legacy"}',
        'sqlcipher_vault_master_salt_v2': 'c2FsdEE=',
      });
      SharedPreferences.setMockInitialValues({
        'has_pin_set': true,
        'cached_profile_uidA': '{"id":"uidA"}',
        'mekaar_vault_pin_lock_enabled': false,
      });

      final repoB = AuthRepository(_FakeSupabaseService('uidB'));
      await repoB.clearStaleLocalStateIfUserChanged('uidB');

      // Akun B tidak boleh mewarisi PIN maupun status has_pin_set legacy
      expect(await repoB.isPINSet(), isFalse);
      expect(await repoB.validatePIN('123456'), isFalse);

      // Material unscoped dibersihkan dari perangkat agar tidak pernah terbaca B
      final storage = MekaarSecureStorage.instance;
      expect(await storage.read(key: 'pin_hash'), isNull);
      expect(await storage.read(key: 'pin_hash_uidB'), isNull);
      expect(await storage.read(key: 'vault_pinless_master_unlock_v1'), isNull);
      expect(await storage.read(key: 'vault_pinless_master_unlock_v1_uidB'), isNull);
      expect(
        await DatabaseKeyService.instance.hasPinlessMasterVaultUnlock(userId: 'uidB'),
        isFalse,
      );

      final prefs = await SharedPreferences.getInstance();
      final vaultLockB = VaultPinLockNotifier(prefs, 'uidB');
      await vaultLockB.initialized;
      expect(vaultLockB.state, isTrue); // Default terkunci, tidak mewarisi false
    });

    test('T-E3-3: Login pemilik sah (uidA tunggal) pasca upgrade memigrasikan PIN, pinless, salt, & toggle ke namespace uidA', () async {
      FlutterSecureStorage.setMockInitialValues({
        'pin_hash': 'saltA:hashA',
        'e2ee_identity_private_v1_uidA': 'privA',
        'vault_pinless_master_unlock_v1': '{"db_key":"kA","aegis_key_b64":"aA"}',
        'sqlcipher_vault_master_salt_v2': 'c2FsdEE=',
      });
      SharedPreferences.setMockInitialValues({
        'has_pin_set': true,
        'cached_profile_uidA': '{"id":"uidA"}',
        'mekaar_vault_pin_lock_enabled': false,
      });

      final repoA = AuthRepository(_FakeSupabaseService('uidA'));
      await repoA.clearStaleLocalStateIfUserChanged('uidA');

      expect(await repoA.isPINSet(), isTrue);

      final storage = MekaarSecureStorage.instance;
      expect(await storage.read(key: 'pin_hash_uidA'), equals('saltA:hashA'));
      expect(await storage.read(key: 'pin_hash'), isNull);
      expect(await storage.read(key: 'vault_pinless_master_unlock_v1_uidA'), isNotNull);
      expect(await storage.read(key: 'vault_pinless_master_unlock_v1'), isNull);
      expect(await storage.read(key: 'sqlcipher_vault_master_salt_v2_uidA'), equals('c2FsdEE='));
      expect(await storage.read(key: 'sqlcipher_vault_master_salt_v2'), isNull);

      final prefs = await SharedPreferences.getInstance();
      final vaultLockA = VaultPinLockNotifier(prefs, 'uidA');
      await vaultLockA.initialized;
      expect(vaultLockA.state, isFalse);

      // Akun B yang masuk berikutnya tetap terisolasi penuh
      final repoB = AuthRepository(_FakeSupabaseService('uidB'));
      await repoB.clearStaleLocalStateIfUserChanged('uidB');
      expect(await repoB.isPINSet(), isFalse);
    });

    test('T-E3-4: Migrasi vault legacy memindahkan DB & .aegis + rewrite local_path SQLite, dan wipeAllSpaces fail-closed per UID', () async {
      final tmpRoot = await Directory.systemTemp.createTemp('mekaar_e3_vault_test_');
      addTearDown(() async {
        if (await tmpRoot.exists()) {
          await tmpRoot.delete(recursive: true);
        }
      });

      final dbDir = Directory('${tmpRoot.path}/dbs')..createSync(recursive: true);
      final appDocsDir = Directory('${tmpRoot.path}/docs')..createSync(recursive: true);

      // Siapkan berkas .aegis & SQLite legacy milik A
      final legacyMasterDir = Directory('${appDocsDir.path}/vault_files/master')
        ..createSync(recursive: true);
      final legacyAegisFile = File('${legacyMasterDir.path}/1001_rahasia.pdf.aegis')
        ..writeAsBytesSync([1, 2, 3, 4]);

      final legacyDbPath = '${dbDir.path}/mekaar_vault.db';
      File(legacyDbPath).writeAsBytesSync([10, 20, 30, 40]);

      // 1. Migrasi vault legacy ke uidA
      await LocalVaultDatabase.instance.migrateLegacyVaultForVerifiedOwner(
        'uidA',
        databasesDirPath: dbDir.path,
        appDocsDirPath: appDocsDir.path,
      );

      final scopedDbPathA = '${dbDir.path}/${LocalVaultDatabase.scopedDbFileName(VaultSpace.master, 'uidA')}';
      expect(File(scopedDbPathA).existsSync(), isTrue);
      expect(File(legacyDbPath).existsSync(), isFalse);

      final migratedFileA = File(
        '${LocalVaultDatabase.scopedVaultFilesPath(appDocsDir.path, VaultSpace.master, 'uidA')}/1001_rahasia.pdf.aegis',
      );
      expect(migratedFileA.existsSync(), isTrue);

      // Rewrite local_path di SQLite pasca migrasi
      final fakeDb = _InMemoryVaultDb([
        {
          'id': 'item-1',
          'local_path': legacyAegisFile.path,
        },
        {
          'id': 'item-already-scoped',
          'local_path': '${LocalVaultDatabase.scopedVaultFilesPath(appDocsDir.path, VaultSpace.master, 'uidA')}/2000_ok.aegis',
        },
      ]);
      final rewritten = await LocalVaultDatabase.rewriteLegacyLocalPathsInDb(
        fakeDb,
        appDocsPath: appDocsDir.path,
        space: VaultSpace.master,
        userId: 'uidA',
      );
      expect(rewritten, equals(1));
      expect(fakeDb.rows[0]['local_path'], equals(migratedFileA.path));
      expect(
        fakeDb.rows[1]['local_path'],
        equals('${LocalVaultDatabase.scopedVaultFilesPath(appDocsDir.path, VaultSpace.master, 'uidA')}/2000_ok.aegis'),
      );

      // 2. Siapkan file & DB terpisah milik uidB pada perangkat yang sama
      final scopedDirB = Directory(
        LocalVaultDatabase.scopedVaultFilesPath(appDocsDir.path, VaultSpace.master, 'uidB'),
      )..createSync(recursive: true);
      final fileB = File('${scopedDirB.path}/2002_milik_b.jpg.aegis')
        ..writeAsBytesSync([9, 8, 7]);
      final scopedDbFileB = File(
        '${dbDir.path}/${LocalVaultDatabase.scopedDbFileName(VaultSpace.master, 'uidB')}',
      )..writeAsBytesSync([5, 5, 5]);

      // 3. Fail-closed: wipeAllSpaces dengan userId kosong/null WAJIB menolak & tidak menyentuh uidA/uidB
      await expectLater(
        () => LocalVaultDatabase.instance.wipeAllSpaces(
          userId: '',
          databasesDirPath: dbDir.path,
          appDocsDirPath: appDocsDir.path,
        ),
        throwsStateError,
      );
      expect(migratedFileA.existsSync(), isTrue);
      expect(fileB.existsSync(), isTrue);
      expect(scopedDbFileB.existsSync(), isTrue);

      // 4. Wipe uidA hanya menghapus milik uidA; data & file uidB 100% utuh
      await LocalVaultDatabase.instance.wipeAllSpaces(
        userId: 'uidA',
        databasesDirPath: dbDir.path,
        appDocsDirPath: appDocsDir.path,
      );
      expect(File(scopedDbPathA).existsSync(), isFalse);
      expect(migratedFileA.existsSync(), isFalse);
      expect(fileB.existsSync(), isTrue);
      expect(scopedDbFileB.existsSync(), isTrue);
    });
  });
}
