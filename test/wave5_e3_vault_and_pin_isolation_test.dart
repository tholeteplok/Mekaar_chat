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

class _FakeFunctionsClient extends Fake implements FunctionsClient {
  @override
  Future<FunctionResponse> invoke(
    String functionName, {
    Map<String, String>? headers,
    Object? body,
    Iterable<MultipartFile>? files,
    Map<String, dynamic>? queryParameters,
    HttpMethod method = HttpMethod.post,
    String? region,
    Future<void>? abortSignal,
  }) async {
    if (functionName == 'login-with-username') {
      return FunctionResponse(
        status: 200,
        data: {
          'session': {
            'refresh_token': 'refresh_token_uidB',
          },
        },
      );
    }
    return FunctionResponse(status: 404, data: {'error': 'Unknown function'});
  }
}

class _FakeGoTrueClient extends Fake implements GoTrueClient {
  User? _currentUser;

  @override
  User? get currentUser => _currentUser;

  @override
  Future<AuthResponse> setSession(
    String refreshToken, {
    String? accessToken,
  }) async {
    _currentUser = User(
      id: 'uidB',
      appMetadata: const {'provider': 'email'},
      userMetadata: const {'username': 'user_b'},
      aud: 'authenticated',
      createdAt: '2026-12-12T00:00:00Z',
    );
    return AuthResponse(user: _currentUser);
  }
}

class _FakeSupabaseClient extends Fake implements SupabaseClient {
  final _FakeFunctionsClient fakeFunctions = _FakeFunctionsClient();
  final _FakeGoTrueClient fakeAuth = _FakeGoTrueClient();

  @override
  FunctionsClient get functions => fakeFunctions;

  @override
  GoTrueClient get auth => fakeAuth;
}

class _FakeSupabaseService extends Fake implements SupabaseService {
  final String? _uid;
  final _FakeSupabaseClient? _client;
  _FakeSupabaseService(this._uid, [this._client]);

  @override
  String? get currentUserId => _client?.fakeAuth.currentUser?.id ?? _uid;

  @override
  User? get currentUser => _client?.fakeAuth.currentUser;

  @override
  SupabaseClient get client => _client!;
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

    test('T-E3-3 regresi: login akun B pasca upgrade lewat alur login tidak mewarisi PIN legacy akun A', () async {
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

      final fakeClient = _FakeSupabaseClient();
      final repoB = AuthRepository(_FakeSupabaseService(null, fakeClient));

      // Masuk melalui metode login publik produksi (bukan memanggil fungsi pembersih langsung)
      final signedInUser = await repoB.signInWithUsernameOrEmail(
        'user_b',
        'PassB123!',
      );
      expect(signedInUser?.id, equals('uidB'));

      // Pembersihan material legacy selesai sebelum penulisan kepemilikan baru
      final storage = MekaarSecureStorage.instance;
      expect(await storage.read(key: 'pin_hash'), isNull);
      expect(await storage.read(key: 'pin_hash_uidB'), isNull);
      expect(await storage.read(key: 'vault_pinless_master_unlock_v1'), isNull);
      expect(await storage.read(key: 'vault_pinless_master_unlock_v1_uidB'), isNull);

      expect(await repoB.isPINSet(), isFalse);
      expect(await repoB.validatePIN('123456'), isFalse);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('has_pin_set'), isNull);
      expect(prefs.getString('last_local_auth_user_id'), equals('uidB'));

      final vaultLockB = VaultPinLockNotifier(prefs, 'uidB');
      await vaultLockB.initialized;
      expect(vaultLockB.state, isTrue);
    });

    test("B-7 regresi: sesi aktif B + wipeAllSpaces('') dan (null) dan ('   ') menolak, berkas B utuh", () async {
      final tmpRoot = await Directory.systemTemp.createTemp('mekaar_b7_wipe_test_');
      addTearDown(() async {
        LocalVaultDatabase.instance.sessionUserIdResolverForTest = null;
        LocalVaultDatabase.instance.setActiveUserIdForTest(null);
        if (await tmpRoot.exists()) {
          await tmpRoot.delete(recursive: true);
        }
      });

      final dbDir = Directory('${tmpRoot.path}/dbs')..createSync(recursive: true);
      final appDocsDir = Directory('${tmpRoot.path}/docs')..createSync(recursive: true);

      // Siapkan DB & berkas milik akun A dan akun B
      final dirA = Directory(LocalVaultDatabase.scopedVaultFilesPath(appDocsDir.path, VaultSpace.master, 'uidA'))
        ..createSync(recursive: true);
      final fileA = File('${dirA.path}/item_a.aegis')..writeAsBytesSync([1, 2, 3]);
      final dbA = File('${dbDir.path}/${LocalVaultDatabase.scopedDbFileName(VaultSpace.master, 'uidA')}')
        ..writeAsBytesSync([4, 5, 6]);

      final dirB = Directory(LocalVaultDatabase.scopedVaultFilesPath(appDocsDir.path, VaultSpace.master, 'uidB'))
        ..createSync(recursive: true);
      final fileB = File('${dirB.path}/item_b.aegis')..writeAsBytesSync([7, 8, 9]);
      final dbB = File('${dbDir.path}/${LocalVaultDatabase.scopedDbFileName(VaultSpace.master, 'uidB')}')
        ..writeAsBytesSync([10, 11, 12]);

      FlutterSecureStorage.setMockInitialValues({
        'vault_pinless_master_unlock_v1_uidA': '{"db_key":"kA","aegis_key_b64":"aA"}',
        'vault_pinless_master_unlock_v1_uidB': '{"db_key":"kB","aegis_key_b64":"aB"}',
      });

      // Simulasikan sesi aktif B (baik di Supabase resolver maupun _activeUserId brankas)
      LocalVaultDatabase.instance.sessionUserIdResolverForTest = () => 'uidB';
      LocalVaultDatabase.instance.setActiveUserIdForTest('uidB');

      // Contoh tandingan perilaku lama: jika memakai fallback (userId ?? _activeUserId) -> session resolver,
      // string kosong/null akan jatuh ke uidB; perilaku B-7 WAJIB menolak keras untuk '', null, dan '   '.
      for (final badUid in <String?>['', null, '   ', '\t\n']) {
        await expectLater(
          () => LocalVaultDatabase.instance.wipeAllSpaces(
            userId: badUid,
            databasesDirPath: dbDir.path,
            appDocsDirPath: appDocsDir.path,
          ),
          throwsStateError,
          reason: 'UID invalid ($badUid) saat sesi B aktif tidak boleh menyentuh brankas B',
        );
      }

      expect(fileB.existsSync(), isTrue);
      expect(dbB.existsSync(), isTrue);
      expect(fileA.existsSync(), isTrue);
      expect(dbA.existsSync(), isTrue);
      expect(
        await MekaarSecureStorage.instance.read(key: 'vault_pinless_master_unlock_v1_uidB'),
        isNotNull,
      );

      // DatabaseKeyService.clearPinlessMasterVaultUnlock dengan '' eksplisit juga menolak
      await expectLater(
        () => DatabaseKeyService.instance.clearPinlessMasterVaultUnlock(userId: ''),
        throwsStateError,
      );
      expect(
        await MekaarSecureStorage.instance.read(key: 'vault_pinless_master_unlock_v1_uidB'),
        isNotNull,
      );

      // Wipe dengan UID eksplisit valid ('  uidA  ') berhasil terisolasi dan berkas B tetap utuh
      final result = await LocalVaultDatabase.instance.wipeAllSpaces(
        userId: '  uidA  ',
        databasesDirPath: dbDir.path,
        appDocsDirPath: appDocsDir.path,
      );
      expect(result.complete, isTrue);
      expect(result.userId, equals('uidA'));
      expect(fileA.existsSync(), isFalse);
      expect(dbA.existsSync(), isFalse);
      expect(fileB.existsSync(), isTrue);
      expect(dbB.existsSync(), isTrue);
      expect(
        await MekaarSecureStorage.instance.read(key: 'vault_pinless_master_unlock_v1_uidB'),
        isNotNull,
      );
    });
  });
}
