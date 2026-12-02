import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:solar_icons/solar_icons.dart';

import '../constants/colors.dart';
import '../constants/dimensions.dart';
import 'custom_app_bar.dart';
import 'mekaar_scaffold.dart';

/// Sudut bingkai crop persegi (1:1) yang dapat ditarik secara manual.
enum CropCorner { topLeft, topRight, bottomLeft, bottomRight }

/// Kalkulator geometri murni untuk manual resizable square crop (rasio 1:1).
class SquareCropMath {
  SquareCropMath._();

  /// Menghitung persegi panjang tampilan gambar terpusat (`BoxFit.contain`)
  /// di dalam area [canvasSize].
  static Rect computeImageDisplayRect(Size canvasSize, Size imageSize) {
    if (canvasSize.isEmpty || imageSize.isEmpty) return Rect.zero;
    final scale = math.min(
      canvasSize.width / imageSize.width,
      canvasSize.height / imageSize.height,
    );
    final width = imageSize.width * scale;
    final height = imageSize.height * scale;
    final left = (canvasSize.width - width) / 2;
    final top = (canvasSize.height - height) / 2;
    return Rect.fromLTWH(left, top, width, height);
  }

  /// Membuat bingkai persegi awal terpusat di dalam [imageRect].
  static Rect initialSquareRect(Rect imageRect, {double fraction = 0.85}) {
    if (imageRect.isEmpty) return Rect.zero;
    final side = math.min(imageRect.width, imageRect.height) * fraction;
    return Rect.fromCenter(
      center: imageRect.center,
      width: side,
      height: side,
    );
  }

  /// Menggeser bingkai [cropRect] sebesar [delta] sambil menjaganya tetap di
  /// dalam batas [bounds].
  static Rect moveRect(Rect cropRect, Offset delta, Rect bounds) {
    if (bounds.isEmpty || cropRect.isEmpty) return cropRect;
    final maxLeft = math.max(bounds.left, bounds.right - cropRect.width);
    final maxTop = math.max(bounds.top, bounds.bottom - cropRect.height);
    final nextLeft = (cropRect.left + delta.dx).clamp(bounds.left, maxLeft).toDouble();
    final nextTop = (cropRect.top + delta.dy).clamp(bounds.top, maxTop).toDouble();
    return Rect.fromLTWH(nextLeft, nextTop, cropRect.width, cropRect.height);
  }

  /// Mengubah ukuran bingkai dari [corner] mengikuti [pointer], dengan sudut
  /// berlawanan tetap terkunci serta mempertahankan rasio 1:1 di dalam [bounds].
  static Rect resizeFromCorner({
    required Rect cropRect,
    required CropCorner corner,
    required Offset pointer,
    required Rect bounds,
    double minSide = 96.0,
  }) {
    if (bounds.isEmpty || cropRect.isEmpty) return cropRect;

    final Offset anchor;
    final double signX;
    final double signY;
    final double maxW;
    final double maxH;

    switch (corner) {
      case CropCorner.topLeft:
        anchor = cropRect.bottomRight;
        signX = -1;
        signY = -1;
        maxW = anchor.dx - bounds.left;
        maxH = anchor.dy - bounds.top;
      case CropCorner.topRight:
        anchor = cropRect.bottomLeft;
        signX = 1;
        signY = -1;
        maxW = bounds.right - anchor.dx;
        maxH = anchor.dy - bounds.top;
      case CropCorner.bottomLeft:
        anchor = cropRect.topRight;
        signX = -1;
        signY = 1;
        maxW = anchor.dx - bounds.left;
        maxH = bounds.bottom - anchor.dy;
      case CropCorner.bottomRight:
        anchor = cropRect.topLeft;
        signX = 1;
        signY = 1;
        maxW = bounds.right - anchor.dx;
        maxH = bounds.bottom - anchor.dy;
    }

    final dx = (pointer.dx - anchor.dx) * signX;
    final dy = (pointer.dy - anchor.dy) * signY;
    final maxSide = math.max(0.0, math.min(maxW, maxH));
    final effectiveMin = math.min(minSide, maxSide);
    final side = math.max(dx, dy).clamp(effectiveMin, maxSide).toDouble();

    final left = signX < 0 ? anchor.dx - side : anchor.dx;
    final top = signY < 0 ? anchor.dy - side : anchor.dy;
    return Rect.fromLTWH(left, top, side, side);
  }

  /// Memetakan koordinat [cropRect] di layar ([displayRect]) menjadi koordinat
  /// piksel pada gambar asli berukuran [imageSize].
  static Rect toSourceImageRect({
    required Rect cropRect,
    required Rect displayRect,
    required Size imageSize,
  }) {
    if (displayRect.isEmpty || imageSize.isEmpty) return Rect.zero;
    final scaleX = imageSize.width / displayRect.width;
    final scaleY = imageSize.height / displayRect.height;

    final left = ((cropRect.left - displayRect.left) * scaleX)
        .clamp(0.0, imageSize.width)
        .toDouble();
    final top = ((cropRect.top - displayRect.top) * scaleY)
        .clamp(0.0, imageSize.height)
        .toDouble();
    final width = (cropRect.width * scaleX)
        .clamp(1.0, math.max(1.0, imageSize.width - left))
        .toDouble();
    final height = (cropRect.height * scaleY)
        .clamp(1.0, math.max(1.0, imageSize.height - top))
        .toDouble();
    return Rect.fromLTWH(left, top, width, height);
  }
}

/// Layar pemotongan foto profil manual dengan bingkai persegi 1:1 yang dapat
/// diperbesar/diperkecil dari keempat sudut serta digeser posisinya.
class AvatarCropScreen extends StatefulWidget {
  final Uint8List imageBytes;
  final int outputSize;

  const AvatarCropScreen({
    super.key,
    required this.imageBytes,
    this.outputSize = 512,
  });

  /// Membuka layar crop dan mengembalikan bytes PNG persegi hasil potongan.
  static Future<Uint8List?> show(
    BuildContext context, {
    required Uint8List imageBytes,
    int outputSize = 512,
  }) {
    return Navigator.of(context).push<Uint8List?>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => AvatarCropScreen(
          imageBytes: imageBytes,
          outputSize: outputSize,
        ),
      ),
    );
  }

  @override
  State<AvatarCropScreen> createState() => _AvatarCropScreenState();
}

class _AvatarCropScreenState extends State<AvatarCropScreen> {
  static const double _cornerHitRadius = 32.0;

  ui.Image? _decodedImage;
  bool _decodeFailed = false;
  bool _isExporting = false;

  Size _lastCanvasSize = Size.zero;
  Rect _displayRect = Rect.zero;
  Rect _cropRect = Rect.zero;

  CropCorner? _activeCorner;
  bool _isMovingCrop = false;

  @override
  void initState() {
    super.initState();
    _decodeImage();
  }

  Future<void> _decodeImage() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.imageBytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() => _decodedImage = frame.image);
    } catch (e) {
      debugPrint('Gagal mendekode gambar crop: $e');
      if (mounted) setState(() => _decodeFailed = true);
    }
  }

  @override
  void dispose() {
    _decodedImage?.dispose();
    super.dispose();
  }

  void _syncGeometryIfNeeded(Size canvasSize) {
    final img = _decodedImage;
    if (img == null || canvasSize.isEmpty) return;
    if (_lastCanvasSize == canvasSize && !_cropRect.isEmpty) return;

    final imageSize = Size(img.width.toDouble(), img.height.toDouble());
    final displayRect = SquareCropMath.computeImageDisplayRect(
      canvasSize,
      imageSize,
    );
    _lastCanvasSize = canvasSize;
    _displayRect = displayRect;
    _cropRect = SquareCropMath.initialSquareRect(displayRect);
  }

  CropCorner? _hitTestCorner(Offset position) {
    if (_cropRect.isEmpty) return null;
    final corners = <CropCorner, Offset>{
      CropCorner.topLeft: _cropRect.topLeft,
      CropCorner.topRight: _cropRect.topRight,
      CropCorner.bottomLeft: _cropRect.bottomLeft,
      CropCorner.bottomRight: _cropRect.bottomRight,
    };
    CropCorner? nearest;
    var bestDistance = _cornerHitRadius;
    for (final entry in corners.entries) {
      final distance = (entry.value - position).distance;
      if (distance <= bestDistance) {
        bestDistance = distance;
        nearest = entry.key;
      }
    }
    return nearest;
  }

  void _onPanStart(DragStartDetails details) {
    if (_cropRect.isEmpty || _isExporting) return;
    final pos = details.localPosition;
    final corner = _hitTestCorner(pos);
    if (corner != null) {
      _activeCorner = corner;
      _isMovingCrop = false;
      return;
    }
    if (_cropRect.contains(pos)) {
      _activeCorner = null;
      _isMovingCrop = true;
    }
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (_cropRect.isEmpty || _displayRect.isEmpty || _isExporting) return;
    final corner = _activeCorner;
    if (corner != null) {
      setState(() {
        _cropRect = SquareCropMath.resizeFromCorner(
          cropRect: _cropRect,
          corner: corner,
          pointer: details.localPosition,
          bounds: _displayRect,
        );
      });
      return;
    }
    if (_isMovingCrop) {
      setState(() {
        _cropRect = SquareCropMath.moveRect(
          _cropRect,
          details.delta,
          _displayRect,
        );
      });
    }
  }

  void _onPanEnd(DragEndDetails _) {
    _activeCorner = null;
    _isMovingCrop = false;
  }

  void _resetCrop() {
    if (_displayRect.isEmpty || _isExporting) return;
    setState(() {
      _cropRect = SquareCropMath.initialSquareRect(_displayRect);
    });
  }

  Future<void> _applyCrop() async {
    final image = _decodedImage;
    if (image == null || _cropRect.isEmpty || _displayRect.isEmpty || _isExporting) {
      return;
    }
    setState(() => _isExporting = true);
    try {
      final imageSize = Size(image.width.toDouble(), image.height.toDouble());
      final srcRect = SquareCropMath.toSourceImageRect(
        cropRect: _cropRect,
        displayRect: _displayRect,
        imageSize: imageSize,
      );
      final targetSide = widget.outputSize.toDouble();
      final dstRect = Rect.fromLTWH(0, 0, targetSide, targetSide);

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, dstRect);
      canvas.drawImageRect(
        image,
        srcRect,
        dstRect,
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      final croppedImage = await picture.toImage(
        widget.outputSize,
        widget.outputSize,
      );
      picture.dispose();
      final byteData = await croppedImage.toByteData(
        format: ui.ImageByteFormat.png,
      );
      croppedImage.dispose();

      if (!mounted) return;
      Navigator.of(context).pop(byteData?.buffer.asUint8List());
    } catch (e) {
      debugPrint('Error exporting cropped avatar: $e');
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return MekaarScaffold(
      forceDark: true,
      appBar: CustomAppBar(
        title: 'Potong Foto Profil',
        textColor: Colors.white,
        iconColor: Colors.white,
        onBackPress: _isExporting ? null : () => Navigator.of(context).pop(),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(MekaarSpacing.lg),
                child: _decodeFailed
                    ? Center(
                        child: Text(
                          'Gagal memuat gambar untuk dipotong.',
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.85)),
                        ),
                      )
                    : _decodedImage == null
                    ? const Center(
                        child: CircularProgressIndicator(color: MekaarColors.primary),
                      )
                    : LayoutBuilder(
                        builder: (ctx, constraints) {
                          _syncGeometryIfNeeded(constraints.biggest);
                          return GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onPanStart: _onPanStart,
                            onPanUpdate: _onPanUpdate,
                            onPanEnd: _onPanEnd,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                RawImage(
                                  image: _decodedImage,
                                  fit: BoxFit.contain,
                                ),
                                CustomPaint(
                                  painter: _SquareCropOverlayPainter(
                                    cropRect: _cropRect,
                                    accentColor: MekaarColors.primary,
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                MekaarSpacing.xl,
                MekaarSpacing.xs,
                MekaarSpacing.xl,
                MekaarSpacing.lg,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Tarik sudut untuk besar/kecilkan • Geser untuk atur posisi',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withValues(alpha: 0.72),
                    ),
                  ),
                  const SizedBox(height: MekaarSpacing.md),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const ValueKey('crop_reset_btn'),
                          onPressed: _decodedImage != null && !_isExporting
                              ? _resetCrop
                              : null,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.35),
                            ),
                            minimumSize: const Size.fromHeight(
                              MekaarSizes.touchTargetMin,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(MekaarRadius.pill),
                            ),
                          ),
                          icon: const Icon(SolarIconsOutline.restart, size: 18),
                          label: const Text('Reset'),
                        ),
                      ),
                      const SizedBox(width: MekaarSpacing.md),
                      Expanded(
                        child: ElevatedButton.icon(
                          key: const ValueKey('crop_apply_btn'),
                          onPressed: _decodedImage != null && !_isExporting
                              ? _applyCrop
                              : null,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: MekaarColors.primary,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(
                              MekaarSizes.touchTargetMin,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(MekaarRadius.pill),
                            ),
                          ),
                          icon: _isExporting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(SolarIconsOutline.checkCircle, size: 18),
                          label: const Text('Terapkan'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SquareCropOverlayPainter extends CustomPainter {
  final Rect cropRect;
  final Color accentColor;

  const _SquareCropOverlayPainter({
    required this.cropRect,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (cropRect.isEmpty) return;

    // 1. Redupkan area di luar bingkai crop persegi
    final outer = Path()..addRect(Offset.zero & size);
    final cutout = Path()..addRect(cropRect);
    final overlay = Path.combine(PathOperation.difference, outer, cutout);
    canvas.drawPath(
      overlay,
      Paint()..color = Colors.black.withValues(alpha: 0.62),
    );

    // 2. Garis grid 3x3 halus di dalam bingkai
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 1.0;
    final thirdW = cropRect.width / 3;
    final thirdH = cropRect.height / 3;
    for (var i = 1; i <= 2; i++) {
      final dx = cropRect.left + thirdW * i;
      canvas.drawLine(
        Offset(dx, cropRect.top),
        Offset(dx, cropRect.bottom),
        gridPaint,
      );
      final dy = cropRect.top + thirdH * i;
      canvas.drawLine(
        Offset(cropRect.left, dy),
        Offset(cropRect.right, dy),
        gridPaint,
      );
    }

    // 3. Bingkai putih persegi 1:1
    canvas.drawRect(
      cropRect,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );

    // 4. Penanda handle siku di keempat sudut
    final handlePaint = Paint()
      ..color = accentColor
      ..strokeWidth = 4.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    const arm = 20.0;

    void drawCorner(Offset corner, double sx, double sy) {
      final path = Path()
        ..moveTo(corner.dx + sx * arm, corner.dy)
        ..lineTo(corner.dx, corner.dy)
        ..lineTo(corner.dx, corner.dy + sy * arm);
      canvas.drawPath(path, handlePaint);
    }

    drawCorner(cropRect.topLeft, 1, 1);
    drawCorner(cropRect.topRight, -1, 1);
    drawCorner(cropRect.bottomLeft, 1, -1);
    drawCorner(cropRect.bottomRight, -1, -1);
  }

  @override
  bool shouldRepaint(covariant _SquareCropOverlayPainter oldDelegate) {
    return oldDelegate.cropRect != cropRect ||
        oldDelegate.accentColor != accentColor;
  }
}
