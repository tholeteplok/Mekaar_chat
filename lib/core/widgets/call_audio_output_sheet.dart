import 'package:flutter/material.dart';
import 'package:solar_icons/solar_icons.dart';

import '../../features/chat/utils/call_audio_output_helper.dart';
import '../constants/colors.dart';
import '../constants/dimensions.dart';
import '../constants/icons.dart';
import '../constants/typography.dart';
import '../services/haptic_service.dart';
import 'mekaar_bottom_sheet.dart';

/// Hasil pilihan pengguna dari [CallAudioOutputSheet].
class CallAudioOutputSelectionResult {
  final CallAudioOutputDevice? selectedDevice;
  final bool requestBluetoothPermission;

  const CallAudioOutputSelectionResult.device(this.selectedDevice)
      : requestBluetoothPermission = false;

  const CallAudioOutputSelectionResult.permissionPrompt()
      : selectedDevice = null,
        requestBluetoothPermission = true;
}

/// Lembaran terpusat untuk memilih perangkat output audio selama panggilan suara/video.
class CallAudioOutputSheet {
  CallAudioOutputSheet._();

  /// Menampilkan pemilih output audio yang sadar Bluetooth, headset kabel, speaker, dan earpiece.
  static Future<CallAudioOutputSelectionResult?> show({
    required BuildContext context,
    required List<CallAudioOutputDevice> devices,
    required String activeKind,
    bool showBluetoothPermissionPrompt = false,
  }) async {
    final normalizedActive = normalizeAudioOutputKind(activeKind);

    return MekaarBottomSheet.show<CallAudioOutputSelectionResult>(
      context: context,
      showDragHandle: true,
      isDismissible: true,
      enableDrag: true,
      builder: (sheetContext) {
        final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Output Audio',
              style: MekaarTypography.headingSM.copyWith(
                fontWeight: FontWeight.bold,
                color: MekaarColors.textPrimaryOf(sheetContext),
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            ...devices.map((device) {
              final isSelected = device.kind == normalizedActive;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _AudioOutputRow(
                  icon: _iconForKind(device.kind),
                  title: device.label,
                  isSelected: isSelected,
                  isDark: isDark,
                  onTap: () {
                    HapticService.trigger(MekaarHapticIntent.selection);
                    Navigator.pop(
                      sheetContext,
                      CallAudioOutputSelectionResult.device(device),
                    );
                  },
                ),
              );
            }),
            if (showBluetoothPermissionPrompt)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _AudioOutputRow(
                  icon: SolarIconsBold.bluetoothWave,
                  title: 'Bluetooth',
                  subtitle: 'Ketuk untuk mengizinkan akses perangkat di sekitar',
                  isSelected: false,
                  isDark: isDark,
                  isMutedAction: true,
                  onTap: () {
                    HapticService.trigger(MekaarHapticIntent.selection);
                    Navigator.pop(
                      sheetContext,
                      const CallAudioOutputSelectionResult.permissionPrompt(),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  static IconData _iconForKind(String kind) {
    switch (normalizeAudioOutputKind(kind)) {
      case audioOutputBluetooth:
        return SolarIconsBold.bluetoothWave;
      case audioOutputWiredHeadset:
        return SolarIconsBold.headphonesRound;
      case audioOutputSpeaker:
        return MekaarIcons.speakerOn;
      case audioOutputEarpiece:
      default:
        return MekaarIcons.speakerOff;
    }
  }
}

class _AudioOutputRow extends StatelessWidget {
  const _AudioOutputRow({
    required this.icon,
    required this.title,
    required this.isSelected,
    required this.isDark,
    required this.onTap,
    this.subtitle,
    this.isMutedAction = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool isSelected;
  final bool isDark;
  final bool isMutedAction;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accentColor = MekaarColors.primary;
    final foregroundColor = isSelected
        ? accentColor
        : (isMutedAction
            ? MekaarColors.textSecondaryOf(context)
            : MekaarColors.textPrimaryOf(context));

    return Material(
      color: isSelected
          ? accentColor.withValues(alpha: isDark ? 0.18 : 0.10)
          : MekaarColors.surface2Of(context),
      borderRadius: BorderRadius.circular(MekaarRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(MekaarRadius.md),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(MekaarRadius.md),
            border: Border.all(
              color: isSelected
                  ? accentColor.withValues(alpha: 0.45)
                  : MekaarColors.border.withValues(alpha: isDark ? 0.10 : 0.06),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, color: foregroundColor, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MekaarTypography.bodyMD.copyWith(
                        fontWeight:
                            isSelected ? FontWeight.bold : FontWeight.w600,
                        color: foregroundColor,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: MekaarTypography.caption.copyWith(
                          color: MekaarColors.textSecondaryOf(context),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (isSelected)
                Icon(
                  MekaarIcons.checkCircle,
                  color: accentColor,
                  size: 20,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
