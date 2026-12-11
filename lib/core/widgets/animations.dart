import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../constants/colors.dart';
import '../constants/motion.dart';
import '../services/haptic_service.dart';

/// Membungkus child agar dapat difokus dengan keyboard (`Tab`), diaktivasi lewat
/// tombol `Enter` atau `Space`, serta menampilkan cincin fokus kontras tinggi.
class MekaarFocusable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onActivate;
  final BorderRadiusGeometry? borderRadius;
  final EdgeInsetsGeometry? focusPadding;
  final bool enabled;
  final bool showFocusHighlight;

  const MekaarFocusable({
    super.key,
    required this.child,
    this.onActivate,
    this.borderRadius,
    this.focusPadding,
    this.enabled = true,
    this.showFocusHighlight = true,
  });

  @override
  State<MekaarFocusable> createState() => _MekaarFocusableState();
}

class _MekaarFocusableState extends State<MekaarFocusable> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final canActivate = widget.enabled && widget.onActivate != null;
    if (!canActivate) {
      return widget.child;
    }

    Widget wrapped = widget.child;
    if (widget.focusPadding != null) {
      wrapped = Padding(padding: widget.focusPadding!, child: wrapped);
    }

    if (widget.showFocusHighlight) {
      wrapped = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: widget.borderRadius ?? BorderRadius.circular(12),
          border: _focused
              ? Border.all(
                  color: MekaarColors.navActiveInkOf(context),
                  width: 2,
                )
              : null,
        ),
        child: wrapped,
      );
    }

    return FocusableActionDetector(
      enabled: true,
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onActivate?.call();
            return null;
          },
        ),
      },
      onShowFocusHighlight: (focused) {
        if (_focused != focused) {
          setState(() => _focused = focused);
        }
      },
      child: wrapped,
    );
  }
}

/// Membungkus child agar mengecil sedikit saat ditekan (press feedback)
/// dengan haptic opsional serta dukungan fokus keyboard (AK-15).
class PressableScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final bool haptic;

  const PressableScale({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.96,
    this.haptic = true,
  });

  @override
  State<PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<PressableScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  void _handleActivate() {
    final action = widget.onTap ?? widget.onLongPress;
    if (action == null) return;
    if (widget.haptic) HapticService.trigger(MekaarHapticIntent.selection);
    action();
  }

  @override
  Widget build(BuildContext context) {
    final animationsDisabled = MediaQuery.disableAnimationsOf(context);
    final isInteractive = widget.onTap != null || widget.onLongPress != null;
    final scaledChild = AnimatedScale(
      scale: _pressed ? widget.scale : 1.0,
      duration: animationsDisabled ? Duration.zero : MekaarMotion.fast,
      curve: MekaarMotion.standard,
      child: widget.child,
    );

    final gesture = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: isInteractive ? (_) => _setPressed(true) : null,
      onTapUp: isInteractive ? (_) => _setPressed(false) : null,
      onTapCancel: isInteractive ? () => _setPressed(false) : null,
      onTap: widget.onTap == null
          ? null
          : () {
              if (widget.haptic) {
                HapticService.trigger(MekaarHapticIntent.selection);
              }
              widget.onTap!();
            },
      onLongPress: widget.onLongPress,
      child: scaledChild,
    );

    if (!isInteractive) {
      return gesture;
    }

    return MekaarFocusable(
      onActivate: _handleActivate,
      child: gesture,
    );
  }
}

/// Entrance animation: fade + slide-up. Dukung [delay] untuk efek staggered
/// pada list (mis. index * 40ms).
class AnimatedAppear extends StatefulWidget {
  final Widget child;
  final Duration delay;
  final Duration duration;
  final double offsetY;
  final Curve curve;

  const AnimatedAppear({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = MekaarMotion.normal,
    this.offsetY = 16,
    this.curve = MekaarMotion.standard,
  });

  @override
  State<AnimatedAppear> createState() => _AnimatedAppearState();
}

class _AnimatedAppearState extends State<AnimatedAppear>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  bool _started = false;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
      return;
    }
    if (_started) return;
    _started = true;
    if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      Future.delayed(widget.delay, () {
        if (mounted && !MediaQuery.disableAnimationsOf(context)) {
          _controller.forward();
        }
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curved = CurvedAnimation(parent: _controller, curve: widget.curve);
    return AnimatedBuilder(
      animation: curved,
      builder: (context, child) {
        return Opacity(
          opacity: curved.value.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, widget.offsetY * (1 - curved.value)),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}
