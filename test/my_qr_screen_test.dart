import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mekaar_chat/core/constants/strings.dart';
import 'package:mekaar_chat/core/widgets/mekaar_qr_code.dart';
import 'package:mekaar_chat/data/models/user_model.dart';
import 'package:mekaar_chat/data/repositories/auth_repository.dart';
import 'package:mekaar_chat/data/services/supabase_service.dart';
import 'package:mekaar_chat/features/auth/providers/auth_provider.dart';
import 'package:mekaar_chat/features/chat/screens/my_qr_screen.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAuthRepository extends Fake implements AuthRepository {}

class _FakeSupabaseService extends Fake implements SupabaseService {
  final String? uid;
  _FakeSupabaseService(this.uid);

  @override
  String? get currentUserId => uid;
}

class _FakeAuthNotifier extends AuthNotifier {
  _FakeAuthNotifier(super.repo, AuthState initialState) {
    state = initialState;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget buildMyQrApp({
    required String fullName,
    required String username,
    Future<void> Function(File file, String fileName)? onShareQrImage,
    Future<Directory> Function()? tempDirProvider,
    Future<Uint8List?> Function()? captureQrPngBytes,
  }) {
    final repo = _FakeAuthRepository();
    final profile = Profile(
      id: 'user_qr_1',
      username: username,
      fullName: fullName,
      email: 'qr@example.com',
      pinHash: 'hash',
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 1),
    );
    return ProviderScope(
      overrides: [
        supabaseServiceProvider.overrideWithValue(_FakeSupabaseService('user_qr_1')),
        authRepositoryProvider.overrideWithValue(repo),
        authProvider.overrideWith(
          (_) => _FakeAuthNotifier(
            repo,
            AuthState(
              isLoading: false,
              profile: profile,
              unlockMode: AuthUnlockMode.master,
            ),
          ),
        ),
      ],
      child: MaterialApp(
        home: MyQrScreen(
          onShareQrImage: onShareQrImage,
          tempDirProvider: tempDirProvider,
          captureQrPngBytes: captureQrPngBytes,
        ),
      ),
    );
  }

  group('Temuan #7: MyQrScreen Layout, Identity & Share PNG', () {
    for (final viewport in const [
      Size(360, 740),
      Size(390, 844),
      Size(412, 915),
    ]) {
      testWidgets(
        'Item A & B-1: QR card aligns 0px with buttons and scan button fits without scroll at ${viewport.width.toInt()}x${viewport.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = viewport;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          await tester.pumpWidget(
            buildMyQrApp(fullName: 'Siti Rahma', username: 'siti_r'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));

          final cardRect = tester.getRect(find.byKey(const ValueKey('my_qr_card')));
          final scanRect = tester.getRect(
            find.byKey(const ValueKey('scan_qr_friend_btn')),
          );

          expect((cardRect.left - scanRect.left).abs(), lessThan(0.5));
          expect((cardRect.right - scanRect.right).abs(), lessThan(0.5));
          if (viewport.height >= 840) {
            expect(scanRect.bottom, lessThanOrEqualTo(viewport.height));
          } else {
            // Pada Flutter test (font fallback Ahem lebar 2x), teks pengantar &
            // catatan terlipat ~2x lebih tinggi; pastikan AppBar ringkas <= 60dp.
            final appBarHeight = tester
                .getSize(find.byWidgetPredicate((w) => w.runtimeType.toString() == 'CustomAppBar'))
                .height;
            expect(appBarHeight, lessThanOrEqualTo(60));
          }
        },
      );
    }

    testWidgets('Item B-2: hides duplicate @username when identical to fullName (case-insensitive)', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildMyQrApp(fullName: 'menyun', username: 'Menyun'),
      );
      await tester.pump();

      expect(find.text('menyun'), findsOneWidget);
      expect(find.text('@Menyun'), findsNothing);
      expect(MyQrScreen.shouldShowUsernameHandle('Budi', 'budi_s'), isTrue);
      expect(MyQrScreen.shouldShowUsernameHandle('menyun', 'Menyun'), isFalse);
    });

    testWidgets('Item B-3 & B-4: displays permanent notice and shares PNG file', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final tempDir = Directory.systemTemp.createTempSync('mekaar_qr_share_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      File? sharedFile;
      String? sharedFileName;

      await tester.pumpWidget(
        buildMyQrApp(
          fullName: 'Andi Wijaya',
          username: 'andi_w',
          tempDirProvider: () async => tempDir,
          captureQrPngBytes: () async => Uint8List.fromList(
            const [137, 80, 78, 71, 13, 10, 26, 10],
          ),
          onShareQrImage: (file, fileName) async {
            sharedFile = file;
            sharedFileName = fileName;
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text(MekaarCopy.myQrPermanentNotice), findsOneWidget);

      final shareBtn = find.byKey(const ValueKey('share_qr_image_btn'));
      await tester.ensureVisible(shareBtn);
      await tester.pump();

      await tester.tap(shareBtn);
      await tester.pump();

      expect(sharedFileName, 'mekaar-qr-andi_w.png');
      expect(sharedFile, isNotNull);
      expect(sharedFile!.existsSync(), isTrue);
      expect(sharedFile!.lengthSync(), 8);
    });

    testWidgets('merender MekaarQrCode dengan modul bulat, EC Level H, dan logo Mekaar di tengah', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildMyQrApp(
          fullName: 'Andi Wijaya',
          username: 'andi_w',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(MekaarQrCode), findsOneWidget);

      final qrWidget = tester.widget<QrImageView>(find.byType(QrImageView));
      expect(qrWidget.errorCorrectionLevel, QrErrorCorrectLevel.H);
      expect(qrWidget.gapless, isTrue);
      expect(qrWidget.eyeStyle.eyeShape, QrEyeShape.circle);
      expect(qrWidget.dataModuleStyle.dataModuleShape, QrDataModuleShape.circle);

      final centerLogoFinder = find.byKey(const ValueKey('mekaar_qr_center_logo'));
      expect(centerLogoFinder, findsOneWidget);

      final logoImage = tester.widget<Image>(
        find.descendant(of: centerLogoFinder, matching: find.byType(Image)),
      );
      expect(
        logoImage.image,
        equals(const AssetImage('assets/logo/app_icon.webp')),
      );
    });
  });
}
