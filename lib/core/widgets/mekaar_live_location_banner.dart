import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:solar_icons/solar_icons.dart';

import '../../data/models/location_payload.dart';
import '../constants/colors.dart';
import '../constants/dimensions.dart';
import '../constants/typography.dart';
import '../services/haptic_service.dart';
import 'mekaar_glass_blur_container.dart';

/// Banner ramping tersemat (pinned) tepat di bawah `ChatAppBar` ketika
/// sesi *Live Location* sedang aktif di dalam ruang obrolan (ala Telegram).
class MekaarLiveLocationBanner extends StatefulWidget {
  final String sharerLabel;
  final DateTime expiresAtUtc;
  final bool canStop;
  final VoidCallback onTap;
  final VoidCallback? onStop;

  const MekaarLiveLocationBanner({
    super.key,
    required this.sharerLabel,
    required this.expiresAtUtc,
    this.canStop = false,
    required this.onTap,
    this.onStop,
  });

  @override
  State<MekaarLiveLocationBanner> createState() =>
      _MekaarLiveLocationBannerState();
}

class _MekaarLiveLocationBannerState extends State<MekaarLiveLocationBanner> {
  static final DateFormat _clockFormat = DateFormat('HH:mm');
  Timer? _tickTimer;

  @override
  void initState() {
    super.initState();
    _tickTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nowUtc = DateTime.now().toUtc();
    final remaining = widget.expiresAtUtc.difference(nowUtc);
    final isExpired = remaining <= Duration.zero;
    if (isExpired) return const SizedBox.shrink();

    final badge = LocationPayload.formatCountdownBadge(remaining);
    final durationLabel =
        (badge.endsWith('j') || badge.endsWith('m')) ? badge : '$badge mnt';
    final untilText = _clockFormat.format(widget.expiresAtUtc.toLocal());
    final safeInk = MekaarColors.safeTextOf(context);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          HapticService.trigger(MekaarHapticIntent.selection);
          widget.onTap();
        },
        child: MekaarGlassBlurContainer(
          borderRadius: BorderRadius.zero,
          blurSigma: 14,
          customColor: MekaarColors.surfaceOf(context).withValues(alpha: 0.90),
          border: Border(
            bottom: BorderSide(
              color: MekaarColors.borderOf(context),
              width: 0.7,
            ),
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: MekaarSpacing.lg,
            vertical: MekaarSpacing.sm,
          ),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: safeInk.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  SolarIconsBold.gps,
                  size: 16,
                  color: safeInk,
                ),
              ),
              const SizedBox(width: MekaarSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Lokasi Live — ${widget.sharerLabel}',
                      style: MekaarTypography.labelLG.copyWith(
                        fontSize: 13,
                        color: MekaarColors.textPrimaryOf(context),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      'Aktif hingga $untilText ($durationLabel tersisa) • Ketuk untuk lihat peta',
                      style: MekaarTypography.subtitle.copyWith(
                        fontSize: 11.5,
                        color: MekaarColors.textSecondaryOf(context),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (widget.canStop && widget.onStop != null) ...[
                const SizedBox(width: MekaarSpacing.xs),
                Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: 'Hentikan berbagi lokasi live',
                  onTap: () {
                    HapticService.trigger(MekaarHapticIntent.warning);
                    widget.onStop!();
                  },
                  child: InkWell(
                    borderRadius: BorderRadius.circular(MekaarRadius.pill),
                    onTap: () {
                      HapticService.trigger(MekaarHapticIntent.warning);
                      widget.onStop!();
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Icon(
                        SolarIconsOutline.closeCircle,
                        size: 20,
                        color: MekaarColors.sosCoral,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
