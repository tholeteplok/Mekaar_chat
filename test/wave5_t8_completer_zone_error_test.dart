import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/services/local_message_database.dart';
import 'package:mekaar_chat/data/services/local_vault_database.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sqlCipherChannel = MethodChannel('com.davidmartos96.sqflite_sqlcipher');

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sqlCipherChannel, null);
    LocalVaultDatabase.instance.databasesDirPathForTest = null;
    LocalVaultDatabase.instance.appDocsDirPathForTest = null;
  });

  test(
    'T-8 (#2): Kegagalan init LocalVaultDatabase & LocalMessageDatabase tidak melempar unhandled zone error (tunggal maupun konkuren)',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('mekaar_t8_zone_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      LocalVaultDatabase.instance.databasesDirPathForTest = tempDir.path;
      LocalVaultDatabase.instance.appDocsDirPathForTest = tempDir.path;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(sqlCipherChannel, (call) async {
        throw PlatformException(
          code: 'INIT_FAILED',
          message: 'simulasi kegagalan buka sqlcipher',
        );
      });

      final unhandledZoneErrors = <Object>[];

      await runZonedGuarded(() async {
        // 1. Pemanggil tunggal LocalVaultDatabase.openVault menerima error tepat sekali
        var vaultCatchCount = 0;
        try {
          await LocalVaultDatabase.instance.openVault(
            key: 'dummy-key-t8',
            userId: 'uid-t8',
          );
        } on PlatformException {
          vaultCatchCount++;
        }
        expect(vaultCatchCount, 1);

        // 2. Pemanggil konkuren LocalVaultDatabase.database (waiter ke-2 ikut menerima error)
        final vaultF1 = LocalVaultDatabase.instance.openVault(
          key: 'dummy-key-t8',
          userId: 'uid-t8',
        );
        final vaultF2 = LocalVaultDatabase.instance.database;
        await expectLater(vaultF1, throwsA(isA<PlatformException>()));
        await expectLater(vaultF2, throwsA(isA<PlatformException>()));

        // 3. Pemanggil tunggal LocalMessageDatabase.database menerima error tepat sekali
        var msgCatchCount = 0;
        try {
          await LocalMessageDatabase.instance.database;
        } on PlatformException {
          msgCatchCount++;
        }
        expect(msgCatchCount, 1);

        // 4. Pemanggil konkuren LocalMessageDatabase.database
        final msgF1 = LocalMessageDatabase.instance.database;
        final msgF2 = LocalMessageDatabase.instance.database;
        await expectLater(msgF1, throwsA(isA<PlatformException>()));
        await expectLater(msgF2, throwsA(isA<PlatformException>()));

        // Beri kesempatan event loop / microtask queue mengering
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }, (error, stack) {
        unhandledZoneErrors.add(error);
      });

      expect(
        unhandledZoneErrors,
        isEmpty,
        reason: 'Tidak boleh ada unhandled async error dari _dbInitCompleter',
      );

      // Verifikasi struktural (contoh tandingan cbc2067 tidak punya .future.ignore())
      final vaultSrc = File('lib/data/services/local_vault_database.dart')
          .readAsStringSync();
      final msgSrc = File('lib/data/services/local_message_database.dart')
          .readAsStringSync();
      expect(vaultSrc, contains('_dbInitCompleter?.future.ignore();'));
      expect(msgSrc, contains('_dbInitCompleter?.future.ignore();'));
      expect(
        vaultSrc.indexOf('_dbInitCompleter?.future.ignore();'),
        lessThan(vaultSrc.indexOf('_dbInitCompleter?.completeError(')),
      );
      expect(
        msgSrc.indexOf('_dbInitCompleter?.future.ignore();'),
        lessThan(msgSrc.indexOf('_dbInitCompleter?.completeError(')),
      );
    },
  );
}
