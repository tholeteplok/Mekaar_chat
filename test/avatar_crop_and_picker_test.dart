import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mekaar_chat/core/widgets/avatar_crop_screen.dart';
import 'package:mekaar_chat/data/services/image_picker_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeImagePicker extends Fake implements ImagePicker {
  int pickCalls = 0;
  XFile? resultToReturn;

  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) async {
    pickCalls++;
    return resultToReturn;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // PNG 1x1 piksel valid untuk dekode di unit/widget test tanpa disk I/O.
  final validPngBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  );

  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SquareCropMath Unit Tests (1:1 Resizable Bounds)', () {
    test('computeImageDisplayRect & initialSquareRect work on landscape and portrait', () {
      const canvas = Size(400, 600);

      final landscapeRect = SquareCropMath.computeImageDisplayRect(
        canvas,
        const Size(1600, 900),
      );
      expect(landscapeRect.width, closeTo(400, 0.01));
      expect(landscapeRect.height, closeTo(225, 0.01));
      expect(landscapeRect.top, closeTo(187.5, 0.01));

      final landscapeCrop = SquareCropMath.initialSquareRect(landscapeRect);
      expect(landscapeCrop.width, closeTo(landscapeCrop.height, 0.001));
      expect(landscapeCrop.center.dx, closeTo(landscapeRect.center.dx, 0.001));
      expect(landscapeCrop.center.dy, closeTo(landscapeRect.center.dy, 0.001));

      final portraitRect = SquareCropMath.computeImageDisplayRect(
        canvas,
        const Size(900, 1600),
      );
      expect(portraitRect.height, closeTo(600, 0.01));
      expect(portraitRect.width, closeTo(337.5, 0.01));

      final portraitCrop = SquareCropMath.initialSquareRect(portraitRect);
      expect(portraitCrop.width, closeTo(portraitCrop.height, 0.001));
      expect(portraitCrop.width, closeTo(337.5 * 0.85, 0.01));
    });

    test('resizeFromCorner keeps strict 1:1 ratio, anchors opposite corner, and clamps bounds', () {
      const bounds = Rect.fromLTWH(0, 100, 400, 300);
      const initial = Rect.fromLTWH(100, 150, 200, 200);

      // Tarik sudut bawah-kanan melebihi batas kanan -> anchor topLeft tetap, clamp ke tepi
      final enlarged = SquareCropMath.resizeFromCorner(
        cropRect: initial,
        corner: CropCorner.bottomRight,
        pointer: const Offset(500, 480),
        bounds: bounds,
      );
      expect(enlarged.width, closeTo(enlarged.height, 0.001));
      expect(enlarged.topLeft, initial.topLeft);
      expect(enlarged.bottom <= bounds.bottom + 0.001, isTrue);
      expect(enlarged.right <= bounds.right + 0.001, isTrue);
      expect(enlarged.width, closeTo(250, 0.001)); // dibatasi (bounds.bottom - 150) = 250

      // Perkecil dari topLeft melewati minimum -> anchor bottomRight tetap, tertahan minSide=96
      final shrunk = SquareCropMath.resizeFromCorner(
        cropRect: initial,
        corner: CropCorner.topLeft,
        pointer: const Offset(280, 330),
        bounds: bounds,
      );
      expect(shrunk.width, closeTo(shrunk.height, 0.001));
      expect(shrunk.bottomRight, initial.bottomRight);
      expect(shrunk.width, closeTo(96, 0.001));

      // Uji topRight & bottomLeft
      final tr = SquareCropMath.resizeFromCorner(
        cropRect: initial,
        corner: CropCorner.topRight,
        pointer: const Offset(340, 110),
        bounds: bounds,
      );
      expect(tr.width, closeTo(tr.height, 0.001));
      expect(tr.bottomLeft, initial.bottomLeft);

      final bl = SquareCropMath.resizeFromCorner(
        cropRect: initial,
        corner: CropCorner.bottomLeft,
        pointer: const Offset(40, 390),
        bounds: bounds,
      );
      expect(bl.width, closeTo(bl.height, 0.001));
      expect(bl.topRight, initial.topRight);
    });

    test('moveRect and toSourceImageRect stay within bounds and map accurately', () {
      const bounds = Rect.fromLTWH(20, 50, 400, 200);
      const crop = Rect.fromLTWH(100, 80, 120, 120);

      final moved = SquareCropMath.moveRect(crop, const Offset(-500, 500), bounds);
      expect(moved.left, closeTo(20, 0.001));
      expect(moved.bottom, closeTo(250, 0.001));
      expect(moved.width, closeTo(120, 0.001));
      expect(moved.height, closeTo(120, 0.001));

      final src = SquareCropMath.toSourceImageRect(
        cropRect: const Rect.fromLTWH(220, 50, 100, 100),
        displayRect: bounds,
        imageSize: const Size(800, 400),
      );
      expect(src.left, closeTo(400, 0.001));
      expect(src.top, closeTo(0, 0.001));
      expect(src.width, closeTo(200, 0.001));
      expect(src.height, closeTo(200, 0.001));
    });
  });

  group('ImagePickerService Single-Pass Flow & Cancel Handling', () {
    testWidgets('picks gallery image directly once, crops, compresses, and writes temp output', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('mekaar_avatar_picker_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final fakePicker = _FakeImagePicker()
        ..resultToReturn = XFile.fromData(
          validPngBytes,
          name: 'photo.png',
          mimeType: 'image/png',
        );

      var cropCalls = 0;
      var compressCalls = 0;
      final service = ImagePickerService(
        picker: fakePicker,
        cropImage: (_, bytes) async {
          cropCalls++;
          expect(bytes, equals(validPngBytes));
          return Uint8List.fromList([10, 20, 30]);
        },
        compressImage: (bytes) async {
          compressCalls++;
          expect(bytes, equals([10, 20, 30]));
          return Uint8List.fromList([99, 98, 97]);
        },
        tempDirProvider: () async => tempDir,
      );

      late BuildContext capturedContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) {
              capturedContext = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      final result = await tester.runAsync(
        () => service.pickAndProcessImage(
          ImageSource.gallery,
          context: capturedContext,
        ),
      );

      expect(fakePicker.pickCalls, 1);
      expect(cropCalls, 1);
      expect(compressCalls, 1);
      expect(result, isNotNull);
      expect(result!.existsSync(), isTrue);
      expect(result.readAsBytesSync(), equals([99, 98, 97]));
    });

    testWidgets('returns null when user cancels picker or cancels cropper', (
      tester,
    ) async {
      final fakePicker = _FakeImagePicker()..resultToReturn = null;
      var cropCalls = 0;

      final cancelledPickerService = ImagePickerService(
        picker: fakePicker,
        cropImage: (_, _) async {
          cropCalls++;
          return null;
        },
      );

      late BuildContext capturedContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) {
              capturedContext = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      final cancelledPick = await cancelledPickerService.pickAndProcessImage(
        ImageSource.gallery,
        context: capturedContext,
      );
      expect(cancelledPick, isNull);
      expect(cropCalls, 0);

      fakePicker.resultToReturn = XFile.fromData(validPngBytes);
      final cancelledCrop = await tester.runAsync(
        () => cancelledPickerService.pickAndProcessImage(
          ImageSource.gallery,
          context: capturedContext,
        ),
      );
      expect(cancelledCrop, isNull);
      expect(cropCalls, 1);
    });
  });

  group('AvatarCropScreen Widget Tests', () {
    testWidgets('renders title, hint, Reset, and Terapkan controls with centralized scaffold', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: AvatarCropScreen(imageBytes: validPngBytes),
          ),
        ),
      );

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump();

      expect(find.text('Potong Foto Profil'), findsOneWidget);
      expect(find.byKey(const ValueKey('crop_reset_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('crop_apply_btn')), findsOneWidget);
      expect(
        find.text('Tarik sudut untuk besar/kecilkan • Geser untuk atur posisi'),
        findsOneWidget,
      );
    });
  });
}
