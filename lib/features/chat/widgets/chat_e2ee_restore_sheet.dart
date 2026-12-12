import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:solar_icons/solar_icons.dart';

import '../../../core/constants/colors.dart';
import '../../../core/constants/dimensions.dart';
import '../../../core/constants/typography.dart';
import '../../../core/widgets/mekaar_bottom_sheet.dart';
import '../../../core/widgets/mekaar_dialog.dart';
import '../../../core/widgets/mekaar_snackbar.dart';
import '../../../data/services/e2ee_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../providers/e2ee_room_status_provider.dart';

/// Bottom sheet modal untuk pemulihan kunci E2EE sesi privat dengan PIN akun atau reset kunci darurat.
class ChatE2eeRestoreSheet {
  const ChatE2eeRestoreSheet._();

  /// Menampilkan bottom sheet pemulihan kunci E2EE.
  static Future<void> show(
    BuildContext context, {
    required WidgetRef ref,
    required String roomId,
    required bool isGroup,
  }) async {
    await MekaarBottomSheet.show<void>(
      context: context,
      showDragHandle: false,
      showCloseButton: false,
      padding: EdgeInsets.zero,
      builder: (_) => _ChatE2eeRestoreSheetBody(
        parentRef: ref,
        roomId: roomId,
        isGroup: isGroup,
      ),
    );
  }
}

class _ChatE2eeRestoreSheetBody extends StatefulWidget {
  final WidgetRef parentRef;
  final String roomId;
  final bool isGroup;

  const _ChatE2eeRestoreSheetBody({
    required this.parentRef,
    required this.roomId,
    required this.isGroup,
  });

  @override
  State<_ChatE2eeRestoreSheetBody> createState() =>
      _ChatE2eeRestoreSheetBodyState();
}

class _ChatE2eeRestoreSheetBodyState extends State<_ChatE2eeRestoreSheetBody> {
  final TextEditingController _pinController = TextEditingController();
  bool _isLoading = false;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pinController = _pinController;
    final ref = widget.parentRef;
    final roomId = widget.roomId;
    final isGroup = widget.isGroup;
    final isLoading = _isLoading;
    final ctx = context;
    void setSheetState(VoidCallback fn) {
      if (mounted) setState(fn);
    }

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(ctx).bottom,
          ),
          child: Container(
            decoration: BoxDecoration(
              color: MekaarColors.surfaceOf(ctx),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(MekaarRadius.xl),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.15),
                  blurRadius: 20,
                  offset: const Offset(0, -4),
                ),
              ],
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: MekaarSpacing.xl,
              vertical: MekaarSpacing.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: MekaarColors.textSecondaryOf(ctx).withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: MekaarSpacing.md),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: MekaarColors.sosCoral.withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        SolarIconsOutline.keyMinimalisticSquare,
                        color: MekaarColors.sosCoral,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: MekaarSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Pulihkan Kunci E2EE',
                            style: MekaarTypography.headingMD.copyWith(
                              color: MekaarColors.textPrimaryOf(ctx),
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            'Masukkan 6-digit PIN untuk memulihkan identitas & pesan baru. '
                            'Riwayat pesan grup lama di server tidak dapat didekripsi ulang.',
                            style: MekaarTypography.caption.copyWith(
                              color: MekaarColors.textSecondaryOf(ctx),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: MekaarSpacing.lg),
                TextField(
                  controller: pinController,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  textAlign: TextAlign.center,
                  style: MekaarTypography.monoLG.copyWith(
                    letterSpacing: 12,
                    fontWeight: FontWeight.bold,
                    color: MekaarColors.textPrimaryOf(ctx),
                  ),
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: '••••••',
                    hintStyle: TextStyle(
                      letterSpacing: 12,
                      color: MekaarColors.textSecondaryOf(ctx).withValues(alpha: 0.4),
                    ),
                    filled: true,
                    fillColor: MekaarColors.surface2Of(ctx),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(MekaarRadius.md),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: MekaarSpacing.lg),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: isLoading
                            ? null
                            : () async {
                                final confirmed =
                                    await MekaarDialog.showTypedConfirmation(
                                  context: ctx,
                                  title: 'Reset Kunci E2EE?',
                                  message:
                                      'Kunci enkripsi lama akan dihapus dan dibuatkan kunci baru. Riwayat pesan terenkripsi lama mungkin tidak dapat didekripsi.',
                                  requiredPhrase: 'RESET ENKRIPSI',
                                  confirmLabel: 'Ya, Reset',
                                  isDestructive: true,
                                );
                                if (confirmed && context.mounted) {
                                  setSheetState(() => _isLoading = true);
                                  try {
                                    await E2eeService.instance
                                        .forceResetIdentity();
                                    ref
                                        .read(authProvider.notifier)
                                        .setE2eeNeedsRestore(false);
                                    ref
                                        .read(e2eeRoomStatusProvider(roomId)
                                            .notifier)
                                        .retry(isGroup: isGroup);
                                    if (ctx.mounted) Navigator.pop(ctx);
                                    if (context.mounted) {
                                      MekaarSnackbar.success(
                                        context,
                                        'Kunci enkripsi baru berhasil dibuat.',
                                      );
                                    }
                                  } catch (_) {
                                    if (ctx.mounted) {
                                      setSheetState(() => _isLoading = false);
                                      MekaarSnackbar.error(
                                        ctx,
                                        'Gagal mereset kunci enkripsi. Periksa koneksi Anda lalu coba lagi.',
                                      );
                                    }
                                  }
                                }
                              },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: MekaarColors.sosCoral,
                          side: BorderSide(
                            color: MekaarColors.sosCoral.withValues(alpha: 0.5),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(MekaarRadius.md),
                          ),
                        ),
                        child: const Text('Reset Kunci'),
                      ),
                    ),
                    const SizedBox(width: MekaarSpacing.md),
                    Expanded(
                      child: FilledButton(
                        onPressed: isLoading
                            ? null
                            : () async {
                                final pin = pinController.text.trim();
                                if (pin.length != 6) return;
                                setSheetState(() => _isLoading = true);
                                final success = await E2eeService.instance
                                    .tryRestoreWithPin(pin);
                                setSheetState(() => _isLoading = false);
                                if (success) {
                                  ref
                                      .read(authProvider.notifier)
                                      .setE2eeNeedsRestore(false);
                                  ref
                                      .read(e2eeRoomStatusProvider(roomId).notifier)
                                      .retry(isGroup: isGroup);
                                  if (ctx.mounted) Navigator.pop(ctx);
                                  if (context.mounted) {
                                    MekaarSnackbar.success(
                                      context,
                                      'Kunci E2EE berhasil dipulihkan!',
                                    );
                                  }
                                } else {
                                  if (ctx.mounted) {
                                    MekaarSnackbar.error(
                                      ctx,
                                      'PIN salah. Silakan coba lagi.',
                                    );
                                  }
                                }
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: MekaarColors.primaryOf(ctx),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(MekaarRadius.md),
                          ),
                        ),
                        child: isLoading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  valueColor:
                                      AlwaysStoppedAnimation<Color>(Colors.white),
                                ),
                              )
                            : const Text('Buka Kunci'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: MekaarSpacing.sm),
              ],
            ),
          ),
        );
  }
}
