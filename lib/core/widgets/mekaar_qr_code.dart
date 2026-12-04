import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../constants/colors.dart';
import '../constants/dimensions.dart';

/// MekaarQrCode — Widget QR Code terpusat bergaya Modern Halus Mekaar.
///
/// Selalu membungkus [QrImageView] di atas kanvas putih solid (high-contrast quiet
/// zone) dengan modul titik bulat ([QrDataModuleShape.circle]), mata QR membulat
/// ([QrEyeShape.circle]), koreksi galat tingkat tertinggi ([QrErrorCorrectLevel.H]),
/// `gapless: true`, dan bingkai squircle logo resmi Mekaar di tengah.
class MekaarQrCode extends StatelessWidget {
  final String data;
  final double size;
  final Color? foregroundColor;
  final Color backgroundColor;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final bool showShadow;
  final bool showCenterLogo;
  final String logoAssetPath;

  const MekaarQrCode({
    super.key,
    required this.data,
    this.size = 210,
    this.foregroundColor,
    this.backgroundColor = Colors.white,
    this.padding = const EdgeInsets.all(14),
    this.borderRadius = MekaarRadius.lg,
    this.showShadow = true,
    this.showCenterLogo = true,
    this.logoAssetPath = 'assets/logo/app_icon.webp',
  });

  @override
  Widget build(BuildContext context) {
    final effectiveFg = foregroundColor ?? MekaarColors.textPrimaryLight;
    final logoOuterSize = (size * 0.23).clamp(40.0, 56.0);
    final outerRadius = logoOuterSize * 0.26;
    final innerRadius = (logoOuterSize - 8) * 0.22;

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: showShadow
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            QrImageView(
              data: data,
              version: QrVersions.auto,
              size: size,
              errorCorrectionLevel: QrErrorCorrectLevel.H,
              gapless: true,
              backgroundColor: backgroundColor,
              eyeStyle: QrEyeStyle(
                eyeShape: QrEyeShape.circle,
                color: effectiveFg,
              ),
              dataModuleStyle: QrDataModuleStyle(
                dataModuleShape: QrDataModuleShape.circle,
                color: effectiveFg,
              ),
            ),
            if (showCenterLogo)
              Container(
                key: const ValueKey('mekaar_qr_center_logo'),
                width: logoOuterSize,
                height: logoOuterSize,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: backgroundColor,
                  borderRadius: BorderRadius.circular(outerRadius),
                  border: Border.all(
                    color: AppColors.blue.withValues(alpha: 0.16),
                    width: 1.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(innerRadius),
                  child: Image.asset(
                    logoAssetPath,
                    fit: BoxFit.cover,
                    semanticLabel: 'Logo Mekaar',
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
