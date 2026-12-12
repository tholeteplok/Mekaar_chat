import 'package:flutter/material.dart';
import '../constants/colors.dart';
import '../constants/motion.dart';
import '../constants/typography.dart';
import '../services/haptic_service.dart';
import 'animations.dart';

/// MekaarSlidingSegmentBar — Bar navigasi segmen tab dengan animasi sliding pill.
///
/// Menggunakan fisika pegas (Curves.easeOutBack) untuk menggeser kapsul
/// sorotan aktif secara halus, lengkap dengan dukungan counter badge.
class MekaarSlidingSegmentBar extends StatelessWidget {
  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onTabSelected;
  final Map<int, int>? badges;
  final Color? activeColor;
  final Color? activeTextColor;
  final double height;
  final double? width;
  final EdgeInsetsGeometry? margin;

  const MekaarSlidingSegmentBar({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onTabSelected,
    this.badges,
    this.activeColor,
    this.activeTextColor,
    this.height = 40.0,
    this.width,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final pillBgColor =
        activeColor ?? (isDark ? const Color(0xFF1E293B) : Colors.white);
    final preferredActiveInk = MekaarColors.navActiveInkOf(context);
    final defaultActiveInk =
        MekaarColors.contrastRatio(preferredActiveInk, pillBgColor) >= 4.5
            ? preferredActiveInk
            : MekaarColors.pickContrastingInk(pillBgColor);
    final textActiveColor = activeTextColor ?? defaultActiveInk;
    final textInactiveColor = MekaarColors.textMutedOf(context);
    final animationsDisabled = MediaQuery.disableAnimationsOf(context);
    final effectiveTabHeight = height < 48 ? 48.0 : height;

    final trackColor = isDark
        ? MekaarColors.surface2Of(context).withValues(alpha: 0.60)
        : MekaarColors.surface2Of(context).withValues(alpha: 0.85);

    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.05);

    Widget bar = Container(
      constraints: BoxConstraints(minHeight: effectiveTabHeight + 6),
      margin: margin ?? const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(100),
        border: Border.all(color: borderColor, width: 0.8),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final tabCount = tabs.length;
          if (tabCount == 0) return const SizedBox.shrink();

          final tabWidth = constraints.maxWidth / tabCount;
          final safeIndex = selectedIndex.clamp(0, tabCount - 1);

          return Stack(
            children: [
              // ── Active Sliding Pill Highlight ──
              AnimatedPositioned(
                duration: animationsDisabled
                    ? Duration.zero
                    : MekaarMotion.pop,
                curve: MekaarMotion.bounce,
                left: safeIndex * tabWidth,
                top: 0,
                bottom: 0,
                width: tabWidth,
                child: Container(
                  decoration: BoxDecoration(
                    color: pillBgColor,
                    borderRadius: BorderRadius.circular(100),
                    boxShadow: [
                      BoxShadow(
                        color: isDark
                            ? Colors.black.withValues(alpha: 0.40)
                            : Colors.black.withValues(alpha: 0.08),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),

              // ── Tab Labels Row ──
              Row(
                children: List.generate(tabCount, (index) {
                  final isSelected = safeIndex == index;
                  final label = tabs[index];
                  final badgeCount = badges?[index] ?? 0;
                  void handleSelect() {
                    if (selectedIndex != index) {
                      HapticService.trigger(MekaarHapticIntent.selection);
                      onTabSelected(index);
                    }
                  }

                  return Expanded(
                    child: Semantics(
                      selected: isSelected,
                      button: true,
                      excludeSemantics: true,
                      label: badgeCount > 0
                          ? '$label ($badgeCount baru)'
                          : label,
                      onTap: handleSelect,
                      child: MekaarFocusable(
                        borderRadius: BorderRadius.circular(10),
                        onActivate: handleSelect,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: handleSelect,
                          child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: effectiveTabHeight,
                          ),
                          child: Center(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Flexible(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 4,
                                      horizontal: 4,
                                    ),
                                    child: Text(
                                      label,
                                      maxLines: 2,
                                      softWrap: true,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                  style: MekaarTypography.labelLG.copyWith(
                                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                                    color: isSelected
                                        ? textActiveColor
                                        : textInactiveColor,
                                    fontSize: height < 34 ? 11.5 : 13.0,
                                  ),
                                    ),
                                  ),
                                ),
                                if (badgeCount > 0) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isSelected
                                        ? textActiveColor
                                        : textActiveColor.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    badgeCount > 99 ? '99+' : '$badgeCount',
                                    style: TextStyle(
                                      color: isSelected
                                          ? MekaarColors.pickContrastingInk(
                                              textActiveColor,
                                            )
                                          : textActiveColor,
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    ),
                  );
                }),
              ),
            ],
          );
        },
      ),
    );

    if (width != null) {
      return SizedBox(width: width, child: bar);
    }
    return bar;
  }
}
