import 'package:flutter/material.dart';
import '../../../core/constants/colors.dart';
import '../../../core/constants/comic_theme_tokens.dart';
import '../../../core/constants/motion.dart';
import '../../../core/constants/dimensions.dart';
import '../../../core/constants/shadows.dart';
import '../../../core/widgets/comic_theme_widgets.dart';

/// Indikator "sedang mengetik" bergaya tiga titik memantul, tampil
/// sebagai bubble kecil di sisi kiri (seperti pesan masuk).
class TypingIndicator extends StatefulWidget {
  final Color? dotColor;
  final bool isComic;
  const TypingIndicator({
    super.key,
    this.dotColor,
    this.isComic = false,
  });

  @override
  State<TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<TypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: MekaarMotion.loop,
  );
  bool? _animationsDisabled;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animationsDisabled = MediaQuery.disableAnimationsOf(context);
    if (_animationsDisabled == animationsDisabled) return;
    _animationsDisabled = animationsDisabled;
    if (animationsDisabled) {
      _controller.stop();
      _controller.value = 0;
    } else {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isComic) {
      final comicPalette = MekaarComicPalette.of(context);
      return Semantics(
        label: 'Sedang mengetik',
        child: ExcludeSemantics(
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                vertical: MekaarSpacing.xs,
                horizontal: MekaarSpacing.lg,
              ),
              child: ComicThoughtCloud(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(
                    3,
                    (i) => _dot(i, overrideColor: comicPalette.thoughtDotColor),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Semantics(
      label: 'Sedang mengetik',
      child: ExcludeSemantics(
        child: Align(
          alignment: Alignment.centerLeft,
          child: Container(
            margin: const EdgeInsets.symmetric(
              vertical: MekaarSpacing.xs,
              horizontal: MekaarSpacing.lg,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: MekaarColors.surfaceOf(context),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(16),
                topRight: Radius.circular(16),
                bottomLeft: Radius.circular(4),
                bottomRight: Radius.circular(16),
              ),
              border: Border.all(
                color: AppColors.blue.withValues(alpha: 0.12),
                width: 0.8,
              ),
              boxShadow: MekaarShadows.bubble,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(3, (i) => _dot(i)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _dot(int index, {Color? overrideColor}) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = (_controller.value - index * 0.2) % 1.0;
        final bounce = t < 0.5 ? (t * 2) : (2 - t * 2);
        return Container(
          width: 7,
          height: 7,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          transform: Matrix4.translationValues(0, -3 * bounce, 0),
          decoration: BoxDecoration(
            color: (overrideColor ?? widget.dotColor ?? AppColors.blue)
                .withValues(alpha: 0.5 + 0.5 * bounce),
            shape: BoxShape.circle,
          ),
        );
      },
    );
  }
}
