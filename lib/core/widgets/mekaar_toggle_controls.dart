import 'package:flutter/material.dart';
import '../constants/colors.dart';
import '../constants/dimensions.dart';
import '../constants/typography.dart';
import '../services/haptic_service.dart';

/// Primitif Switch terpusat MEKAAR dengan hit-area minimum 48×48 dp,
/// warna kontras adaptif, haptic feedback, serta [Semantics] tunggal tanpa duplikasi.
class MekaarSwitchControl extends StatelessWidget {
  const MekaarSwitchControl({
    super.key,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
    this.controlKey,
    this.activeColor,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String semanticLabel;
  final Key? controlKey;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final themePrimary = activeColor ?? MekaarColors.primaryOf(context);
    return Semantics(
      toggled: value,
      enabled: onChanged != null,
      label: semanticLabel,
      excludeSemantics: true,
      onTap: onChanged == null
          ? null
          : () {
              HapticService.trigger(MekaarHapticIntent.selection);
              onChanged!(!value);
            },
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: MekaarSizes.touchTargetMin,
          minHeight: MekaarSizes.touchTargetMin,
        ),
        child: Center(
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: Switch.adaptive(
            key: controlKey,
            value: value,
            onChanged: onChanged == null
                ? null
                : (val) {
                    HapticService.trigger(MekaarHapticIntent.selection);
                    onChanged!(val);
                  },
            activeThumbColor: themePrimary,
            activeTrackColor: themePrimary.withValues(alpha: 0.35),
            inactiveThumbColor: MekaarColors.textMutedOf(context),
            inactiveTrackColor: MekaarColors.surface2Of(context),
          ),
        ),
      ),
    );
  }
}

/// Primitif baris Switch aksesibel dengan ikon/leading opsional, judul, subjudul,
/// target sentuh minimal 48 dp, serta pengumuman TalkBack satu kesatuan.
class MekaarSwitchTile extends StatelessWidget {
  const MekaarSwitchTile({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.controlKey,
    this.activeColor,
    this.padding,
    this.borderRadius,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Key? controlKey;
  final Color? activeColor;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final themePrimary = activeColor ?? MekaarColors.primaryOf(context);
    final combinedLabel = subtitle != null && subtitle!.isNotEmpty
        ? '$title, $subtitle'
        : title;

    final VoidCallback? handleToggleTap = onChanged == null
        ? null
        : () {
            HapticService.trigger(MekaarHapticIntent.selection);
            onChanged!(!value);
          };

    return Semantics(
      toggled: value,
      excludeSemantics: true,
      enabled: onChanged != null,
      label: combinedLabel,
      onTap: handleToggleTap,
      child: InkWell(
        borderRadius: borderRadius ?? BorderRadius.circular(MekaarRadius.md),
        onTap: handleToggleTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: MekaarSizes.touchTargetMin,
          ),
          child: Padding(
            padding: padding ??
                const EdgeInsets.symmetric(
                  horizontal: MekaarSpacing.md,
                  vertical: MekaarSpacing.sm,
                ),
            child: Row(
              children: [
                if (leading != null) ...[
                  ExcludeSemantics(child: leading!),
                  const SizedBox(width: MekaarSpacing.md),
                ],
                Expanded(
                  child: ExcludeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: MekaarTypography.bodyMD.copyWith(
                            fontWeight: FontWeight.w600,
                            color: onChanged == null
                                ? MekaarColors.textMutedOf(context)
                                : MekaarColors.textPrimaryOf(context),
                          ),
                        ),
                        if (subtitle != null && subtitle!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            style: MekaarTypography.subtitle.copyWith(
                              color: MekaarColors.textSecondaryOf(context),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: MekaarSpacing.sm),
                ExcludeSemantics(
                  child: Switch.adaptive(
                    key: controlKey,
                    value: value,
                    onChanged: onChanged == null
                        ? null
                        : (val) {
                            HapticService.trigger(MekaarHapticIntent.selection);
                            onChanged!(val);
                          },
                    activeThumbColor: themePrimary,
                    activeTrackColor: themePrimary.withValues(alpha: 0.35),
                    inactiveThumbColor: MekaarColors.textMutedOf(context),
                    inactiveTrackColor: MekaarColors.surface2Of(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Posisi kotak centang pada [MekaarCheckboxTile].
enum MekaarCheckboxPosition { leading, trailing }

/// Primitif baris Checkbox terpusat MEKAAR dengan hit-area >= 48×48 dp,
/// haptic feedback, dan [Semantics] `checked` tunggal tanpa membaca ganda.
class MekaarCheckboxTile extends StatelessWidget {
  const MekaarCheckboxTile({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
    this.subtitle,
    this.leading,
    this.position = MekaarCheckboxPosition.leading,
    this.activeColor,
    this.controlKey,
    this.tileKey,
    this.labelStyle,
    this.subtitleStyle,
    this.padding,
    this.borderRadius,
    this.crossAxisAlignment = CrossAxisAlignment.center,
    this.labelTopPadding = 0,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String label;
  final String? subtitle;
  final Widget? leading;
  final MekaarCheckboxPosition position;
  final Color? activeColor;
  final Key? controlKey;
  final Key? tileKey;
  final TextStyle? labelStyle;
  final TextStyle? subtitleStyle;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final CrossAxisAlignment crossAxisAlignment;
  final double labelTopPadding;

  @override
  Widget build(BuildContext context) {
    final effectiveActive = activeColor ?? MekaarColors.primaryOf(context);
    final combinedSemantic = subtitle != null && subtitle!.isNotEmpty
        ? '$label, $subtitle'
        : label;

    final checkboxBox = ExcludeSemantics(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: MekaarSizes.touchTargetMin,
          minHeight: MekaarSizes.touchTargetMin,
        ),
        child: Center(
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: Checkbox(
            key: controlKey,
            value: value,
            activeColor: effectiveActive,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(4),
            ),
            onChanged: onChanged == null
                ? null
                : (val) {
                    HapticService.trigger(MekaarHapticIntent.selection);
                    onChanged!(val ?? false);
                  },
          ),
        ),
      ),
    );

    final textColumn = Expanded(
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.only(top: labelTopPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: labelStyle ??
                    MekaarTypography.bodyMD.copyWith(
                      color: MekaarColors.textPrimaryOf(context),
                      fontWeight: FontWeight.w600,
                    ),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: subtitleStyle ??
                      MekaarTypography.bodySM.copyWith(
                        color: MekaarColors.textMutedOf(context),
                      ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return Semantics(
      checked: value,
      enabled: onChanged != null,
      label: combinedSemantic,
      child: InkWell(
        key: tileKey,
        borderRadius: borderRadius ?? BorderRadius.circular(MekaarRadius.sm),
        onTap: onChanged == null
            ? null
            : () {
                HapticService.trigger(MekaarHapticIntent.selection);
                onChanged!(!value);
              },
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: MekaarSizes.touchTargetMin,
          ),
          child: Padding(
            padding: padding ??
                const EdgeInsets.symmetric(
                  horizontal: MekaarSpacing.xs,
                  vertical: 2,
                ),
            child: Row(
              crossAxisAlignment: crossAxisAlignment,
              children: [
                if (position == MekaarCheckboxPosition.leading) ...[
                  checkboxBox,
                  const SizedBox(width: MekaarSpacing.xs),
                ],
                if (leading != null) ...[
                  ExcludeSemantics(child: leading!),
                  const SizedBox(width: MekaarSpacing.md),
                ],
                textColumn,
                if (position == MekaarCheckboxPosition.trailing) ...[
                  const SizedBox(width: MekaarSpacing.sm),
                  checkboxBox,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
