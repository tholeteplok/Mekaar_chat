import 'package:flutter/material.dart';
import 'package:solar_icons/solar_icons.dart';

import '../constants/colors.dart';
import '../constants/motion.dart';
import '../constants/typography.dart';
import '../services/haptic_service.dart';
import 'animations.dart';

/// Header visual yang konsisten untuk halaman utama pada bottom navigation.
///
/// Mendukung mode judul dengan subtitle (misal: [MekaarLiveSafetyPill])
/// serta transisi halus ke mode pencarian penuh (Expandable Search Bar).
class MekaarTabHeader extends StatefulWidget {
  const MekaarTabHeader({
    super.key,
    required this.title,
    this.titleColor,
    this.subtitle,
    this.action,
    this.isSearchActive = false,
    this.searchController,
    this.searchFocusNode,
    this.onSearchChanged,
    this.onSearchClosed,
    this.searchHint = 'Cari chat atau teman...',
    this.isSubHeaderSearch = false,
    this.pullProgress = 0.0,
    this.isRefreshing = false,
  });

  final String title;
  final Color? titleColor;
  final Widget? subtitle;
  final Widget? action;
  final bool isSearchActive;
  final TextEditingController? searchController;
  final FocusNode? searchFocusNode;
  final ValueChanged<String>? onSearchChanged;
  final VoidCallback? onSearchClosed;
  final String? searchHint;

  /// Jika true, Search Bar ditampilkan sebagai sub-row yang memanjang di bawah header
  /// (ala Telegram / iOS), bukan menggantikan seluruh baris judul.
  final bool isSubHeaderSearch;

  /// Nilai progres tarikan overscroll dari koordinator (0.0 sampai 1.0)
  final double pullProgress;

  /// Menandakan apakah proses sinkronisasi / refresh sedang berjalan
  final bool isRefreshing;

  @override
  State<MekaarTabHeader> createState() => _MekaarTabHeaderState();
}

class _MekaarTabHeaderState extends State<MekaarTabHeader> {
  FocusNode? _internalSearchFocusNode;

  FocusNode get _effectiveFocusNode =>
      widget.searchFocusNode ?? (_internalSearchFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    if (widget.searchFocusNode == null) {
      _internalSearchFocusNode = FocusNode();
    }
  }

  @override
  void didUpdateWidget(covariant MekaarTabHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isSearchActive && !oldWidget.isSearchActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _effectiveFocusNode.canRequestFocus) {
          _effectiveFocusNode.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _internalSearchFocusNode?.dispose();
    super.dispose();
  }

  Widget _buildSearchMode([double progress = 1.0]) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final searchBg = isDark
        ? MekaarColors.surface2Of(context).withValues(alpha: 0.75)
        : MekaarColors.surface2Of(context);

    // Incoming trajectory offset untuk prefix icon kaca pembesar
    final iconOffsetX = 12.0 * (1.0 - progress);
    final iconOffsetY = -8.0 * (1.0 - progress);

    return Container(
      key: const ValueKey('search_mode_header'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: searchBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: MekaarColors.cardBorderOf(context).withValues(alpha: 0.8),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Transform.translate(
            offset: Offset(iconOffsetX, iconOffsetY),
            child: Icon(
              SolarIconsOutline.magnifier,
              color: MekaarColors.textSecondaryOf(context),
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              key: const ValueKey('mekaar_tab_header_search_input'),
              focusNode: _effectiveFocusNode,
              controller: widget.searchController,
              onChanged: widget.onSearchChanged,
              textInputAction: TextInputAction.search,
              style: MekaarTypography.bodyMD.copyWith(
                color: MekaarColors.textPrimaryOf(context),
                fontWeight: FontWeight.w600,
              ),
              decoration: InputDecoration(
                hintText: widget.searchHint ?? 'Cari...',
                hintStyle: MekaarTypography.bodyMD.copyWith(
                  color: MekaarColors.textSecondaryOf(context),
                ),
                border: InputBorder.none,
                focusedBorder: InputBorder.none,
                enabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                filled: false,
                fillColor: Colors.transparent,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          () {
            final hasSearchText =
                widget.searchController?.text.isNotEmpty ?? false;
            void handleClear() {
              widget.searchController?.clear();
              widget.onSearchChanged?.call('');
            }

            return AnimatedOpacity(
              opacity: hasSearchText ? 1.0 : 0.0,
              duration: context.motion(MekaarMotion.fast),
              curve: Curves.easeInOut,
              child: IgnorePointer(
                ignoring: !hasSearchText,
                child: Semantics(
                  button: hasSearchText,
                  excludeSemantics: true,
                  label: 'Hapus kata kunci pencarian',
                  onTap: hasSearchText ? handleClear : null,
                  child: MekaarFocusable(
                    enabled: hasSearchText,
                    borderRadius: BorderRadius.circular(999),
                    onActivate: handleClear,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: handleClear,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        child: Center(
                          widthFactor: 1.0,
                          heightFactor: 1.0,
                          child: Icon(
                            SolarIconsOutline.closeCircle,
                            color: MekaarColors.textSecondaryOf(context),
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }(),
          const SizedBox(width: 4),
          () {
            void handleCancel() {
              HapticService.trigger(MekaarHapticIntent.selection);
              _effectiveFocusNode.unfocus();
              widget.onSearchClosed?.call();
            }

            return Semantics(
              button: true,
              excludeSemantics: true,
              label: 'Tutup pencarian',
              onTap: handleCancel,
              child: MekaarFocusable(
                borderRadius: BorderRadius.circular(12),
                onActivate: handleCancel,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: handleCancel,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: Center(
                      widthFactor: 1.0,
                      heightFactor: 1.0,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 8,
                        ),
                        child: Text(
                          'Batal',
                          style: MekaarTypography.labelMD.copyWith(
                            color: MekaarColors.primaryOf(context),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }(),
        ],
      ),
    );
  }

  Widget _buildNormalMode() {
    final isDark = MekaarColors.isDarkContext(context);
    final effectiveTitleColor = widget.titleColor ??
        (widget.title == 'Mekaar' && !isDark
            ? MekaarColors.primaryOf(context)
            : MekaarColors.textPrimaryOf(context));

    final titleText = Text(
      widget.title,
      style: MekaarTypography.headingLG.copyWith(
        color: effectiveTitleColor,
        letterSpacing: -0.5,
        fontWeight: FontWeight.w800,
      ),
    );

    return Row(
      key: const ValueKey('normal_mode_header'),
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              titleText,
              if (widget.subtitle != null) ...[
                const SizedBox(height: 4),
                widget.subtitle!,
              ],
            ],
          ),
        ),
        if (widget.action != null) ...[
          const SizedBox(width: 8),
          widget.action!,
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isSubHeaderSearch) {
      final showSearchBar = widget.isSearchActive || widget.pullProgress > 0.05;

      return Semantics(
        header: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildNormalMode(),
              if (widget.isRefreshing) ...[
                const SizedBox(height: 6),
                Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: MekaarColors.primaryOf(context),
                    ),
                  ),
                ),
              ],
              AnimatedCrossFade(
                firstChild: const SizedBox(width: double.infinity, height: 0),
                secondChild: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(
                      end: widget.isSearchActive
                          ? 1.0
                          : widget.pullProgress.clamp(0.0, 1.0),
                    ),
                    duration: widget.isSearchActive
                        ? context.motion(MekaarMotion.normal)
                        : (widget.pullProgress > 0
                            ? Duration.zero
                            : context.motion(MekaarMotion.fast)),
                    curve: MekaarMotion.standard,
                    builder: (context, p, _) {
                      final translateY = -12.0 * (1.0 - p);
                      final scale = 0.94 + (0.06 * p);
                      final opacity = (p * 1.5 - 0.05).clamp(0.0, 1.0);

                      return Opacity(
                        opacity: opacity,
                        child: Transform.translate(
                          offset: Offset(0, translateY),
                          child: Transform.scale(
                            scale: scale,
                            alignment: Alignment.topCenter,
                            child: _buildSearchMode(p),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                crossFadeState: showSearchBar
                    ? CrossFadeState.showSecond
                    : CrossFadeState.showFirst,
                duration: context.motion(MekaarMotion.normal),
                firstCurve: Curves.easeInCubic,
                secondCurve: MekaarMotion.standard,
              ),
            ],
          ),
        ),
      );
    }

    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: AnimatedSwitcher(
          duration: context.motion(MekaarMotion.normal),
          switchInCurve: MekaarMotion.standard,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) {
            return FadeTransition(
              opacity: animation,
              child: SizeTransition(
                sizeFactor: animation,
                axisAlignment: 0.0,
                child: child,
              ),
            );
          },
          child: widget.isSearchActive
              ? _buildSearchMode()
              : _buildNormalMode(),
        ),
      ),
    );
  }
}
