import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:logger/logger.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import '../models/vault_item.dart';
import 'aegis_memory_guard_service.dart';
import 'aegis_shredder_service.dart';
import 'aegis_stream_cipher_service.dart';
import 'database_key_service.dart';
import 'supabase_service.dart';

/// Hasil penghapusan brankas per-UID agar kegagalan parsial terlaporkan (B-7).
class VaultWipeResult {
  final String userId;
  final int deletedDbFiles;
  final int deletedVaultFiles;
  final List<String> failedPaths;
  final bool secretsWipeFailed;

  const VaultWipeResult({
    required this.userId,
    required this.deletedDbFiles,
    required this.deletedVaultFiles,
    required this.failedPaths,
    required this.secretsWipeFailed,
  });

  bool get complete => failedPaths.isEmpty && !secretsWipeFailed;
}

/// Database SQLite lokal terenkripsi (SQLCipher AES-256) untuk Brankas Berkas 3-Jalur.
///
/// Fitur Keamanan:
/// 1. Terkunci matematis menggunakan KDF (Argon2id / PBKDF2 legacy) per jalur masuk:
///    - Master (`mekaar_vault.db`)
///    - Guest (`mekaar_vault_guest.db`)
///    - Duress (`mekaar_vault_decoy.db`)
/// 2. Database antar ruang terisolasi fisik dan kriptografis secara total.
/// 3. Migrasi otomatis dari SQLite plaintext legacy khusus ruang Master disertai shredding.
class LocalVaultDatabase {
  LocalVaultDatabase._();
  static final LocalVaultDatabase instance = LocalVaultDatabase._();

  static final Logger _logger = Logger();
  static const String _tableName = 'vault_items';
  static const int _dbVersion = 1;

  Database? _db;
  Completer<Database>? _dbInitCompleter;
  VaultSpace _activeSpace = VaultSpace.master;
  String? _activeUserId;

  @visibleForTesting
  String? Function()? sessionUserIdResolverForTest;

  @visibleForTesting
  void setActiveUserIdForTest(String? uid) {
    _activeUserId = uid;
  }

  /// Menstandarkan segmen ID akun untuk penamaan berkas & direktori brankas.
  static String? sanitizeUserId(String? userId) {
    final clean = userId?.trim();
    if (clean == null || clean.isEmpty) return null;
    return clean.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  }

  /// Menghasilkan nama berkas SQLCipher brankas yang terscope per-UID (PM-09).
  static String scopedDbFileName(VaultSpace space, String? userId) {
    final safeUid = sanitizeUserId(userId);
    if (safeUid == null) return space.dbFileName;
    final base = space.dbFileName.replaceFirst('.db', '');
    return '${base}_$safeUid.db';
  }

  /// Menghasilkan path direktori berkas `.aegis` yang terscope per-UID & ruang PIN.
  static String scopedVaultFilesPath(
    String appDocsPath,
    VaultSpace space,
    String? userId,
  ) {
    final safeUid = sanitizeUserId(userId);
    if (safeUid == null) {
      return '$appDocsPath/vault_files/${space.folderName}';
    }
    return '$appDocsPath/vault_files/$safeUid/${space.folderName}';
  }

  String? _resolveEffectiveUserId(String? explicitUserId) {
    final clean = explicitUserId?.trim();
    if (clean != null && clean.isNotEmpty) return clean;
    if (sessionUserIdResolverForTest != null) {
      return sessionUserIdResolverForTest!();
    }
    if (SupabaseService.isInitialized) {
      return SupabaseService().currentUserId;
    }
    return null;
  }

  /// Memeriksa apakah brankas sedang dalam status terbuka
  bool get isUnlocked => _db != null && _db!.isOpen;

  /// Ruang brankas yang sedang aktif saat ini.
  VaultSpace get activeSpace => _activeSpace;

  /// ID akun pemilik brankas yang sedang dibuka.
  String? get activeUserId => _activeUserId;

  /// Memeriksa apakah database yang terbuka saat ini adalah Decoy (Duress)
  bool get isDuress => _activeSpace == VaultSpace.duress;

  /// Membuka brankas berkas menggunakan kunci enkripsi SQLCipher yang diturunkan dari PIN.
  Future<Database> openVault({
    required String key,
    bool isDuress = false,
    VaultSpace? space,
    String? pin,
    String? userId,
  }) async {
    if (_db != null && _db!.isOpen) {
      await _db!.close();
      _db = null;
      _dbInitCompleter = null;
    }

    final resolvedSpace = DatabaseKeyService.resolveVaultSpace(
      space: space,
      isDuress: isDuress,
    );
    final resolvedUserId = _resolveEffectiveUserId(userId);
    _activeSpace = resolvedSpace;
    _activeUserId = resolvedUserId;
    _dbInitCompleter = Completer<Database>();

    try {
      final dbPath = await getDatabasesPath();
      final fileName = scopedDbFileName(resolvedSpace, resolvedUserId);
      final path = '$dbPath/$fileName';

      // Migrasi SQLite plaintext legacy hanya saat konteks single-account lama (tanpa UID scope)
      if (resolvedSpace == VaultSpace.master && resolvedUserId == null) {
        await _checkAndMigrateLegacyPlaintextDb(path, key);
      }

      try {
        _db = await openDatabase(
          path,
          password: key,
          version: _dbVersion,
          onCreate: _onCreate,
        );
      } catch (openErr) {
        // Coba auto-migrasi dari legacy SQLCipher key jika db sudah ada tapi belum di-rekey ke Argon2id v2
        var legacyKey = DatabaseKeyService.instance.activeLegacyVaultKey;
        if (legacyKey == null && pin != null && pin.isNotEmpty) {
          try {
            legacyKey = await DatabaseKeyService.instance.deriveLegacyVaultKey(
              pin,
              space: resolvedSpace,
            );
          } catch (_) {}
        }
        if (legacyKey != null && await File(path).exists()) {
          _logger.w('Mencoba membuka brankas dengan legacy PBKDF2 key dan re-key ke Argon2id v2...');
          _db = await openDatabase(
            path,
            password: legacyKey,
            version: _dbVersion,
            onCreate: _onCreate,
          );
          // Rekey SQLCipher database ke key Argon2id v2 yang baru
          await _db!.execute("PRAGMA rekey = '$key';");
          _logger.i('✅ Rekey database brankas ke Argon2id v2 berhasil!');
        } else {
          rethrow;
        }
      }

      // Perbaiki path berkas .aegis lama bila database baru saja dimigrasikan ke UID
      if (resolvedUserId != null) {
        try {
          final appDocDir = await getApplicationDocumentsDirectory();
          await rewriteLegacyLocalPathsInDb(
            _db!,
            appDocsPath: appDocDir.path,
            space: resolvedSpace,
            userId: resolvedUserId,
          );
        } catch (e) {
          _logger.w('Gagal menyesuaikan local_path brankas pasca migrasi: $e');
        }
      }

      _dbInitCompleter!.complete(_db!);
      return _db!;
    } catch (e, stack) {
      _logger.e('Gagal menginisialisasi database brankas SQLCipher: $e', error: e, stackTrace: stack);
      _dbInitCompleter?.completeError(e, stack);
      _dbInitCompleter = null;
      rethrow;
    }
  }

  /// Melakukan re-keying database brankas dan berkas `.aegis` yang sedang terbuka
  /// ketika PIN pemilik jalur tersebut diubah (misalnya Honeypot Decoy Swap di Guest Mode).
  Future<bool> rekeyOpenVault({
    required VaultSpace space,
    required String newPin,
  }) async {
    if (_db == null || !_db!.isOpen || _activeSpace != space) {
      return false;
    }

    final oldSlotId = DatabaseKeyService.instance.activeVaultKeySlotId;
    final derived = await DatabaseKeyService.instance.deriveVaultKeyForRekey(
      newPin,
      space: space,
    );

    await _db!.execute("PRAGMA rekey = '${derived.key}';");

    if (oldSlotId != null && derived.slotId != null && oldSlotId != derived.slotId) {
      final rows = await _db!.query(_tableName);
      for (final row in rows) {
        final item = VaultItem.fromMap(row);
        if (!item.localPath.endsWith('.aegis')) continue;
        final encFile = File(item.localPath);
        if (!await encFile.exists()) continue;

        File? tempPlain;
        final rekeyPath = '${item.localPath}.rekey';
        try {
          tempPlain = await AegisStreamCipherService.instance.decryptToTempFile(
            encryptedPath: item.localPath,
            keySlotId: oldSlotId,
            fileExtension: item.fileName.split('.').last,
          );
          await AegisStreamCipherService.instance.encryptFileStream(
            srcPath: tempPlain.path,
            dstPath: rekeyPath,
            keySlotId: derived.slotId!,
          );
          await File(rekeyPath).rename(item.localPath);
        } catch (e) {
          _logger.w('Gagal re-enkripsi berkas brankas ${item.fileName}: $e');
          try {
            await DatabaseKeyService.instance.shredFile(File(rekeyPath));
          } catch (_) {}
        } finally {
          if (tempPlain != null) {
            try {
              await DatabaseKeyService.instance.shredFile(tempPlain);
            } catch (_) {}
          }
        }
      }
    }

    DatabaseKeyService.instance.setActiveVaultKey(
      derived.key,
      space: space,
      slotId: derived.slotId,
    );

    if (oldSlotId != null && derived.slotId != null && oldSlotId != derived.slotId) {
      try {
        await AegisMemoryGuardService.instance.zeroizeKey(oldSlotId);
      } catch (_) {}
    }

    return true;
  }

  Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;

    if (_dbInitCompleter != null) {
      return _dbInitCompleter!.future;
    }

    final activeKey = DatabaseKeyService.instance.activeVaultKey;
    if (activeKey == null) {
      throw StateError('Brankas berkas terkunci. Verifikasi PIN diperlukan untuk membuka database.');
    }

    return openVault(
      key: activeKey,
      space: DatabaseKeyService.instance.activeVaultSpace,
      userId: _activeUserId,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE $_tableName (
        id TEXT PRIMARY KEY,
        original_message_id TEXT,
        file_name TEXT NOT NULL,
        file_type TEXT NOT NULL,
        local_path TEXT NOT NULL,
        file_size INTEGER NOT NULL,
        mime_type TEXT,
        sender_name TEXT,
        sender_id TEXT,
        room_id TEXT,
        saved_at TEXT NOT NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_vault_file_type ON $_tableName(file_type)',
    );
    await db.execute(
      'CREATE INDEX idx_vault_saved_at ON $_tableName(saved_at DESC)',
    );
  }

  /// Memeriksa apakah file lokal masih berformat SQLite teks polos (legacy).
  /// Jika ya, migrasikan datanya ke database SQLCipher terenkripsi, lalu musnahkan file lama.
  Future<void> _checkAndMigrateLegacyPlaintextDb(String path, String key) async {
    final file = File(path);
    if (!await file.exists()) return;

    try {
      final raf = await file.open(mode: FileMode.read);
      final headerBytes = await raf.read(16);
      await raf.close();

      const sqliteMagic = [
        0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66,
        0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00,
      ];

      bool isLegacyPlaintext = true;
      if (headerBytes.length >= 16) {
        for (int i = 0; i < 16; i++) {
          if (headerBytes[i] != sqliteMagic[i]) {
            isLegacyPlaintext = false;
            break;
          }
        }
      } else {
        isLegacyPlaintext = false;
      }

      if (!isLegacyPlaintext) return;

      _logger.w('⚠️ Terdeteksi database brankas lama (plaintext). Memulai auto-migrasi ke SQLCipher...');
      final legacyPath = '$path.legacy_plaintext';
      await file.rename(legacyPath);

      final legacyDb = await openDatabase(legacyPath);
      List<Map<String, dynamic>> rows = [];
      try {
        rows = await legacyDb.query(_tableName);
      } catch (_) {}
      await legacyDb.close();

      final encryptedDb = await openDatabase(
        path,
        password: key,
        version: _dbVersion,
        onCreate: _onCreate,
      );

      if (rows.isNotEmpty) {
        final batch = encryptedDb.batch();
        for (final row in rows) {
          batch.insert(_tableName, row, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      }
      await encryptedDb.close();

      await DatabaseKeyService.instance.shredFile(File(legacyPath));
      _logger.i('✅ Auto-migrasi brankas ke SQLCipher selesai. File plaintext lama telah dimusnahkan secara forensik.');
    } catch (e, st) {
      _logger.e('Gagal melakukan migrasi database brankas legacy: $e', error: e, stackTrace: st);
    }
  }

  /// Memasukkan item berkas baru ke brankas.
  Future<void> insertItem(VaultItem item) async {
    try {
      final db = await database;
      await db.insert(
        _tableName,
        item.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (e) {
      _logger.e('Gagal menyimpan item ke brankas: $e');
      rethrow;
    }
  }

  /// Mengambil daftar item brankas dengan filter tipe dan query pencarian opsional.
  Future<List<VaultItem>> getItems({
    VaultFileType? filter,
    String? query,
  }) async {
    try {
      final db = await database;
      final whereClauses = <String>[];
      final whereArgs = <dynamic>[];

      if (filter != null) {
        whereClauses.add('file_type = ?');
        whereArgs.add(filter.name);
      }

      if (query != null && query.trim().isNotEmpty) {
        whereClauses.add('(file_name LIKE ? OR sender_name LIKE ?)');
        final escaped = '%${query.trim()}%';
        whereArgs.add(escaped);
        whereArgs.add(escaped);
      }

      final whereString =
          whereClauses.isNotEmpty ? whereClauses.join(' AND ') : null;

      final results = await db.query(
        _tableName,
        where: whereString,
        whereArgs: whereArgs.isNotEmpty ? whereArgs : null,
        orderBy: 'saved_at DESC',
      );

      return results.map((map) => VaultItem.fromMap(map)).toList();
    } catch (e) {
      _logger.e('Gagal memuat item brankas: $e');
      return [];
    }
  }

  /// Mengambil satu item berdasarkan ID.
  Future<VaultItem?> getItemById(String id) async {
    try {
      final db = await database;
      final results = await db.query(
        _tableName,
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (results.isEmpty) return null;
      return VaultItem.fromMap(results.first);
    } catch (e) {
      _logger.e('Gagal mengambil item brankas by ID: $e');
      return null;
    }
  }

  /// Menghapus catatan item dari database brankas.
  Future<int> deleteItem(String id) async {
    try {
      final db = await database;
      return await db.delete(
        _tableName,
        where: 'id = ?',
        whereArgs: [id],
      );
    } catch (e) {
      _logger.e('Gagal menghapus item dari brankas: $e');
      return 0;
    }
  }

  /// Menghitung jumlah berkas di brankas berdasarkan tipe.
  Future<int> countItems({VaultFileType? filter}) async {
    try {
      final db = await database;
      String? whereString;
      List<dynamic>? whereArgs;

      if (filter != null) {
        whereString = 'file_type = ?';
        whereArgs = [filter.name];
      }

      final result = await db.rawQuery(
        'SELECT COUNT(*) as count FROM $_tableName${whereString != null ? " WHERE $whereString" : ""}',
        whereArgs,
      );

      return Sqflite.firstIntValue(result) ?? 0;
    } catch (e) {
      _logger.e('Gagal menghitung item brankas: $e');
      return 0;
    }
  }

  /// Menutup koneksi database (untuk testing atau saat reset akun).
  Future<void> close() async {
    _activeSpace = VaultSpace.master;
    _activeUserId = null;
    if (_db != null && _db!.isOpen) {
      await _db!.close();
      _db = null;
      _dbInitCompleter = null;
    }
  }

  /// Menulis ulang kolom `vault_items.local_path` yang masih menunjuk ke direktori
  /// legacy unscoped (`vault_files/<space>/...`) ke direktori ter-scope UID
  /// (`vault_files/<uid>/<space>/...`) setelah migrasi pemilik terverifikasi (T-E3-4).
  static Future<int> rewriteLegacyLocalPathsInDb(
    Database db, {
    required String appDocsPath,
    required VaultSpace space,
    required String userId,
  }) async {
    final safeUid = sanitizeUserId(userId);
    if (safeUid == null) return 0;

    final legacyFolderMarker = '/vault_files/${space.folderName}/';
    final scopedBase = scopedVaultFilesPath(appDocsPath, space, userId);
    final rows = await db.query(
      _tableName,
      columns: ['id', 'local_path'],
    );

    var updated = 0;
    for (final row in rows) {
      final id = row['id'] as String?;
      final rawPath = row['local_path'] as String?;
      if (id == null || rawPath == null || rawPath.isEmpty) continue;
      final normalized = rawPath.replaceAll('\\', '/');
      final markerIdx = normalized.indexOf(legacyFolderMarker);
      if (markerIdx == -1) continue;
      final fileRel = normalized.substring(markerIdx + legacyFolderMarker.length);
      if (fileRel.isEmpty) continue;
      final nextPath = '$scopedBase/$fileRel';
      if (nextPath != rawPath) {
        await db.update(
          _tableName,
          {'local_path': nextPath},
          where: 'id = ?',
          whereArgs: [id],
        );
        updated++;
      }
    }
    return updated;
  }

  /// Memigrasikan berkas DB SQLCipher legacy (`mekaar_vault*.db`) & direktori
  /// `.aegis` unscoped (`vault_files/{master,guest,duress}`) ke ruang ter-scope
  /// milik [userId] HANYA setelah kepemilikan tunggal akun terverifikasi (T-E3-4).
  Future<void> migrateLegacyVaultForVerifiedOwner(
    String userId, {
    String? databasesDirPath,
    String? appDocsDirPath,
  }) async {
    final safeUid = sanitizeUserId(userId);
    if (safeUid == null) return;

    try {
      await close();
    } catch (_) {}

    try {
      final dbPath = databasesDirPath ?? await getDatabasesPath();
      for (final space in VaultSpace.values) {
        final legacyDbPath = '$dbPath/${space.dbFileName}';
        final scopedDbPath = '$dbPath/${scopedDbFileName(space, userId)}';
        final legacyDbFile = File(legacyDbPath);
        final scopedDbFile = File(scopedDbPath);
        if (!await scopedDbFile.exists() && await legacyDbFile.exists()) {
          for (final suffix in const ['', '-wal', '-shm', '-journal']) {
            final src = File('$legacyDbPath$suffix');
            final dst = File('$scopedDbPath$suffix');
            if (await src.exists() && !await dst.exists()) {
              try {
                await src.rename(dst.path);
              } catch (_) {
                await src.copy(dst.path);
                await src.delete();
              }
            }
          }
        }
      }
    } catch (e) {
      _logger.w('Gagal migrasi DB brankas legacy untuk $safeUid: $e');
    }

    try {
      final resolvedAppDocs =
          appDocsDirPath ?? (await getApplicationDocumentsDirectory()).path;
      for (final space in VaultSpace.values) {
        final legacyDir = Directory(
          '$resolvedAppDocs/vault_files/${space.folderName}',
        );
        if (!await legacyDir.exists()) continue;

        final scopedDir = Directory(
          scopedVaultFilesPath(resolvedAppDocs, space, userId),
        );
        if (!await scopedDir.exists()) {
          await scopedDir.create(recursive: true);
        }

        await for (final entity in legacyDir.list(
          recursive: false,
          followLinks: false,
        )) {
          if (entity is File) {
            final fileName =
                entity.uri.pathSegments.isNotEmpty
                    ? entity.uri.pathSegments.last
                    : entity.path.split(Platform.pathSeparator).last;
            final dstPath = '${scopedDir.path}/$fileName';
            if (!await File(dstPath).exists()) {
              try {
                await entity.rename(dstPath);
              } catch (_) {
                await entity.copy(dstPath);
                await entity.delete();
              }
            }
          }
        }

        try {
          if (await legacyDir.list(followLinks: false).isEmpty) {
            await legacyDir.delete();
          }
        } catch (_) {}
      }
    } catch (e) {
      _logger.w('Gagal migrasi berkas .aegis legacy untuk $safeUid: $e');
    }
  }

  /// Menghapus seluruh berkas database SQLCipher brankas (Master, Guest, Duress)
  /// beserta folder berkas brankas terenkripsi (`vault_files/<uid>/`) saat hapus akun.
  /// FAIL-CLOSED (T-E3-4, B-7): mewajibkan [userId] eksplisit non-kosong (trim)
  /// tanpa fallback sesi aktif/`_activeUserId` agar tidak pernah menyentuh akun lain.
  Future<VaultWipeResult> wipeAllSpaces({
    required String? userId,
    String? databasesDirPath,
    String? appDocsDirPath,
  }) async {
    final effectiveUserId = userId?.trim();
    final safeUid = sanitizeUserId(effectiveUserId);
    if (effectiveUserId == null ||
        effectiveUserId.isEmpty ||
        safeUid == null) {
      throw StateError(
        'wipeAllSpaces ditolak: userId eksplisit non-kosong wajib diberikan (tanpa fallback sesi) untuk mencegah penghapusan data akun lain.',
      );
    }

    final failedPaths = <String>[];
    var deletedDbFiles = 0;
    var deletedVaultFiles = 0;
    var secretsWipeFailed = false;

    if (_activeUserId == null || _activeUserId == effectiveUserId) {
      try {
        await close();
      } catch (e) {
        _logger.w('Gagal menutup koneksi brankas saat wipe ($safeUid): $e');
      }
    }

    try {
      final dbPath = databasesDirPath ?? await getDatabasesPath();
      final dbFileNames = <String>{
        for (final space in VaultSpace.values)
          scopedDbFileName(space, effectiveUserId),
      };
      for (final fileName in dbFileNames) {
        final basePath = '$dbPath/$fileName';
        for (final suffix in const ['', '-wal', '-shm', '-journal']) {
          final file = File('$basePath$suffix');
          try {
            if (await file.exists()) {
              await AegisShredderService.instance.shredFile(file.path);
              if (await file.exists()) {
                await file.delete();
              }
              if (await file.exists()) {
                failedPaths.add(file.path);
              } else {
                deletedDbFiles++;
              }
            }
          } catch (e) {
            _logger.w('Gagal menghapus berkas DB brankas ${file.path}: $e');
            failedPaths.add(file.path);
          }
        }
      }
    } catch (e) {
      _logger.w('Gagal mengakses direktori DB brankas saat wipe ($safeUid): $e');
      failedPaths.add('databases:$safeUid');
    }

    try {
      final resolvedAppDocs =
          appDocsDirPath ?? (await getApplicationDocumentsDirectory()).path;
      final vaultRoot = Directory('$resolvedAppDocs/vault_files/$safeUid');
      if (await vaultRoot.exists()) {
        await for (final entity in vaultRoot.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is File) {
            try {
              await AegisShredderService.instance.shredFile(entity.path);
              if (!await entity.exists()) {
                deletedVaultFiles++;
              }
            } catch (e) {
              _logger.w('Gagal shred berkas brankas ${entity.path}: $e');
              failedPaths.add(entity.path);
            }
          }
        }
        if (await vaultRoot.exists()) {
          try {
            await vaultRoot.delete(recursive: true);
          } catch (e) {
            _logger.w('Gagal menghapus direktori brankas ${vaultRoot.path}: $e');
            failedPaths.add(vaultRoot.path);
          }
        }
      }
    } catch (e) {
      _logger.w('Gagal mengakses direktori berkas brankas ($safeUid): $e');
      failedPaths.add('vault_files:$safeUid');
    }

    try {
      await DatabaseKeyService.instance.wipeScopedSecretsForUser(
        effectiveUserId,
      );
    } catch (e) {
      _logger.w('Gagal menghapus secret kunci brankas ($safeUid): $e');
      secretsWipeFailed = true;
    }

    final result = VaultWipeResult(
      userId: effectiveUserId,
      deletedDbFiles: deletedDbFiles,
      deletedVaultFiles: deletedVaultFiles,
      failedPaths: List<String>.unmodifiable(failedPaths),
      secretsWipeFailed: secretsWipeFailed,
    );
    if (!result.complete) {
      _logger.w(
        'wipeAllSpaces ($safeUid) selesai parsial: failedPaths=${result.failedPaths}, secretsWipeFailed=${result.secretsWipeFailed}',
      );
    }
    return result;
  }

  @visibleForTesting
  Future<void> closeForTest() => close();
}
