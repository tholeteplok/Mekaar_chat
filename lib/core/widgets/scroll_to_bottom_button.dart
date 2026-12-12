import 'package:flutter/material.dart';
import 'package:solar_icons/solar_icons.dart';
import '../constants/colors.dart';
import '../constants/dimensions.dart';
import '../constants/motion.dart';
import 'animations.dart';

/// Tombol scroll-to-bottom mengambang. Muncul saat user scroll menjauh dari
/// bottom chat. Opsional menampilkan badge jumlah pesan baru.
class ScrollToBottomButton extends StatelessWidget {
  final VoidCallback onTap;
  final int newMessageCount;
  final bool visible;
  final Color? accentColor;
  final Color? iconColor;

  const ScrollToBottomButton({
    super.key,
    required this.onTap,
    this.newMessageCount = 0,
    this.visible = false,
    this.accentColor,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    final motionDuration = context.motion(MekaarMotion.fast);

    return ExcludeSemantics(
      excluding: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1.0 : 0.0,
        duration: motionDuration,
        child: AnimatedScale(
          scale: visible ? 1.0 : (context.reduceMotion ? 1.0 : 0.5),
          duration: motionDuration,
          curve: MekaarMotion.bounce,
          child: Semantics(
            button: true,
            excludeSemantics: true,
            label: 'Ke pesan terbaru',
            onTap: visible ? onTap : null,
            child: Tooltip(
              message: 'Ke pesan terbaru',
              excludeFromSemantics: true,
              child: MekaarFocusable(
                enabled: visible,
                borderRadius: BorderRadius.circular(999),
                onActivate: visible ? onTap : null,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: visible ? onTap : null,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: Center(
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: MekaarColors.surfaceOf(context),
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: MekaarColors.textMutedOf(context)
                                  .withValues(alpha: 0.15),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Icon(
                              SolarIconsOutline.altArrowDown,
                              color:
                                  iconColor ?? MekaarColors.textPrimaryOf(context),
                              size: 22,
                            ),
                            if (newMessageCount > 0)
                              Positioned(
                                top: -2,
                                right: -2,
                                child: Container(
                                  constraints: const BoxConstraints(minWidth: 18),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: accentColor ?? AppColors.blue,
                                    borderRadius: BorderRadius.circular(
                                      MekaarRadius.pill,
                                    ),
                                  ),
                                  child: Text(
                                    newMessageCount > 99
                                        ? '99+'
                                        : '$newMessageCount',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
