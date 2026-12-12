import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:solar_icons/solar_icons.dart';

import '../../../data/models/location_payload.dart';
import '../../constants/colors.dart';
import '../../constants/dimensions.dart';
import '../../constants/motion.dart';
import '../../constants/typography.dart';
import '../../services/haptic_service.dart';
import '../avatar.dart';

/// Kartu preview peta visual untuk [MessageType.location] (statis & lokasi live).
///
/// Menggabungkan preview peta bergaya Telegram (ujung-ke-ujung rapi, pin/avatar di
/// tengah peta, countdown ring menit untuk live) dengan kontrol WhatsApp
/// (status waktu pembaruan & tombol "Berhenti Berbagi" langsung saat live aktif).
class LocationBubbleCard extends StatefulWidget {
  final LocationPayload payload;
  final bool isMe;
  final Color textColor;
  final String? fontFamily;
  final String? senderName;
  final String? senderAvatarUrl;
  final VoidCallback onTap;
  final VoidCallback? onStopLive;
  final int? totalDurationMinutes;

  const LocationBubbleCard({
    super.key,
    required this.payload,
    required this.isMe,
    required this.textColor,
    required this.onTap,
    this.fontFamily,
    this.senderName,
    this.senderAvatarUrl,
    this.onStopLive,
    this.totalDurationMinutes,
  });

  @override
  State<LocationBubbleCard> createState() => _LocationBubbleCardState();
}

class _LocationBubbleCardState extends State<LocationBubbleCard>
    with SingleTickerProviderStateMixin {
  static final DateFormat _clockFormat = DateFormat('HH:mm');
  late final AnimationController _pulseController;
  Timer? _tickTimer;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: MekaarMotion.loop,
    );
    _syncTickTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulseAnimation();
  }

  @override
  void didUpdateWidget(covariant LocationBubbleCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.payload.isLive != widget.payload.isLive ||
        oldWidget.payload.expiresAtUtc != widget.payload.expiresAtUtc ||
        oldWidget.payload.lastUpdatedAtUtc != widget.payload.lastUpdatedAtUtc ||
        oldWidget.payload.legacyRemainingSeconds !=
            widget.payload.legacyRemainingSeconds) {
      _syncTickTimer();
      _syncPulseAnimation();
    }
  }

  bool _isStaleLive(DateTime nowUtc) =>
      widget.payload.isLive &&
      !widget.payload.isExpiredAt(nowUtc) &&
      widget.payload.isStaleAt(nowUtc);

  void _syncTickTimer() {
    _tickTimer?.cancel();
    _tickTimer = null;

    final nowUtc = DateTime.now().toUtc();
    final isActiveLive =
        widget.payload.isLive && !widget.payload.isExpiredAt(nowUtc);
    if (isActiveLive) {
      _tickTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (!mounted) return;
        final currentNow = DateTime.now().toUtc();
        if (widget.payload.isExpiredAt(currentNow)) {
          _tickTimer?.cancel();
          _tickTimer = null;
          _pulseController.stop();
        } else if (_isStaleLive(currentNow)) {
          _pulseController.stop();
        }
        setState(() {});
      });
    }
  }

  void _syncPulseAnimation() {
    final nowUtc = DateTime.now().toUtc();
    final isActiveLive =
        widget.payload.isLive && !widget.payload.isExpiredAt(nowUtc);
    final isStale = _isStaleLive(nowUtc);
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;

    if (isActiveLive && !isStale && !reduceMotion) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat();
      }
    } else {
      _pulseController.stop();
    }
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nowUtc = DateTime.now().toUtc();
    final isLive = widget.payload.isLive;
    final isExpired = isLive && widget.payload.isExpiredAt(nowUtc);
    final isActiveLive = isLive && !isExpired;
    final isStale = isActiveLive && widget.payload.isStaleAt(nowUtc);
    final remaining = widget.payload.remainingAt(nowUtc);

    final mutedInk = widget.isMe
        ? widget.textColor.withValues(alpha: 0.82)
        : MekaarColors.textSecondaryOf(context);
    final liveColor = widget.isMe
        ? Colors.white
        : MekaarColors.safeTextOf(context);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          HapticService.trigger(MekaarHapticIntent.selection);
          widget.onTap();
        },
        borderRadius: BorderRadius.circular(MekaarRadius.card - 4),
        child: SizedBox(
          width: 244,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // ── Viewport Peta Snapshot OSM ──
              _buildMapSnapshot(
                context,
                isLive: isLive,
                isActiveLive: isActiveLive,
                isStale: isStale,
                isExpired: isExpired,
              ),

              const SizedBox(height: MekaarSpacing.sm),

              // ── Footer Informasi Manusiawi ──
              if (!isLive)
                _buildStaticFooter(context, mutedInk)
              else
                _buildLiveFooter(
                  context,
                  nowUtc: nowUtc,
                  isActiveLive: isActiveLive,
                  isStale: isStale,
                  remaining: remaining,
                  liveColor: liveColor,
                  mutedInk: mutedInk,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMapSnapshot(
    BuildContext context, {
    required bool isLive,
    required bool isActiveLive,
    required bool isStale,
    required bool isExpired,
  }) {
    const double previewWidth = 244;
    const double previewHeight = 132;

    final isDark = MekaarColors.isDarkContext(context);
    final gridColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : MekaarColors.accentOf(context).withValues(alpha: 0.10);

    return ClipRRect(
      borderRadius: BorderRadius.circular(MekaarRadius.base),
      child: SizedBox(
        width: previewWidth,
        height: previewHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Latar grid kartografi statis lokal tanpa permintaan jaringan ke CDN OSM (LK-01)
            Container(
              color: MekaarColors.surface2Of(context),
              child: CustomPaint(
                painter: _CartographicGridPainter(lineColor: gridColor),
              ),
            ),

            // Overlay lembut bila sesi Live sudah berakhir
            if (isExpired)
              Container(
                color: Colors.black.withValues(alpha: 0.28),
              ),

            // Marker tengah (Avatar + radar untuk Live, Pin merah untuk Statis)
            Center(
              child: isLive
                  ? _buildLiveCenterMarker(
                      context,
                      isActiveLive: isActiveLive,
                      isStale: isStale,
                    )
                  : _buildStaticPinMarker(),
            ),

            // Badge Live / Terhenti / Berakhir di kiri atas
            if (isLive)
              Positioned(
                left: 6,
                top: 6,
                child: Builder(
                  builder: (context) {
                    final badgeColor = isActiveLive
                        ? (isStale
                              ? MekaarColors.warnAmber
                              : MekaarColors.guardianTeal)
                        : MekaarColors.surface3Of(context);
                    final badgeFg = isActiveLive
                        ? (isStale ? Colors.black87 : MekaarColors.textOnTeal)
                        : MekaarColors.textSecondaryOf(context);
                    final badgeIcon = isActiveLive
                        ? (isStale
                              ? SolarIconsOutline.clockCircle
                              : SolarIconsBold.gps)
                        : SolarIconsOutline.mapPoint;
                    final badgeText = isActiveLive
                        ? (isStale ? 'TERHENTI' : 'LIVE')
                        : 'BERAKHIR';

                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: badgeColor,
                        borderRadius: BorderRadius.circular(MekaarRadius.pill),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            badgeIcon,
                            size: 11,
                            color: badgeFg,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            badgeText,
                            style: MekaarTypography.labelSM.copyWith(
                              fontSize: 9.5,
                              color: badgeFg,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStaticPinMarker() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: MekaarColors.sosRed,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: const Icon(
            SolarIconsBold.mapPoint,
            color: Colors.white,
            size: 18,
          ),
        ),
        Container(
          width: 6,
          height: 6,
          margin: const EdgeInsets.only(top: 2),
          decoration: BoxDecoration(
            color: MekaarColors.sosRed.withValues(alpha: 0.5),
            shape: BoxShape.circle,
          ),
        ),
      ],
    );
  }

  Widget _buildLiveCenterMarker(
    BuildContext context, {
    required bool isActiveLive,
    required bool isStale,
  }) {
    final ringColor = isActiveLive
        ? (isStale ? MekaarColors.warnAmber : MekaarColors.guardianTeal)
        : MekaarColors.textMutedOf(context);
    final displayInitial =
        (widget.senderName != null && widget.senderName!.trim().isNotEmpty)
        ? widget.senderName!.trim()[0].toUpperCase()
        : (widget.isMe ? 'A' : 'P');

    return SizedBox(
      width: 68,
      height: 68,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (isActiveLive && !isStale)
            AnimatedBuilder(
              animation: _pulseController,
              builder: (context, _) {
                final t = _pulseController.value;
                return Container(
                  width: 38 + (t * 28),
                  height: 38 + (t * 28),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ringColor.withValues(alpha: 0.30 * (1.0 - t)),
                    border: Border.all(
                      color: ringColor.withValues(alpha: 0.50 * (1.0 - t)),
                      width: 1.5,
                    ),
                  ),
                );
              },
            ),
          Container(
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              border: Border.all(color: ringColor, width: 2.5),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.24),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Avatar(
              initial: displayInitial,
              imageUrl: widget.senderAvatarUrl,
              size: 32,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStaticFooter(BuildContext context, Color mutedInk) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Lokasi Terbagikan',
                style: MekaarTypography.labelLG.copyWith(
                  fontSize: 13.5,
                  color: widget.textColor,
                  fontFamily: widget.fontFamily,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                'Ketuk untuk lihat rute & alamat',
                style: MekaarTypography.subtitle.copyWith(
                  fontSize: 11.5,
                  color: mutedInk,
                  fontFamily: widget.fontFamily,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: MekaarSpacing.xs),
        Icon(
          SolarIconsOutline.altArrowRight,
          size: 16,
          color: mutedInk,
        ),
      ],
    );
  }

  Widget _buildLiveFooter(
    BuildContext context, {
    required DateTime nowUtc,
    required bool isActiveLive,
    required bool isStale,
    required Duration remaining,
    required Color liveColor,
    required Color mutedInk,
  }) {
    final badgeText = LocationPayload.formatCountdownBadge(remaining);
    final updatedText = LocationPayload.formatLastUpdated(
      widget.payload.lastUpdatedAtUtc,
      nowUtc,
    );
    final untilText = widget.payload.expiresAtUtc != null
        ? ' • Hingga ${_clockFormat.format(widget.payload.expiresAtUtc!.toLocal())}'
        : '';

    final totalSeconds = (widget.totalDurationMinutes ?? 15) * 60;
    final progress = isActiveLive && totalSeconds > 0
        ? (remaining.inSeconds / totalSeconds).clamp(0.05, 1.0)
        : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isActiveLive
                        ? (isStale ? 'Lokasi Live Terhenti' : 'Lokasi Live')
                        : 'Lokasi Live Berakhir',
                    style: MekaarTypography.labelLG.copyWith(
                      fontSize: 13.5,
                      color: widget.textColor,
                      fontFamily: widget.fontFamily,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isActiveLive
                        ? (isStale
                              ? 'Pembaruan terhenti • $updatedText'
                              : '$updatedText$untilText')
                        : 'Berbagi lokasi telah selesai',
                    style: MekaarTypography.subtitle.copyWith(
                      fontSize: 11.5,
                      color: mutedInk,
                      fontFamily: widget.fontFamily,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (isActiveLive && !isStale) ...[
              const SizedBox(width: MekaarSpacing.sm),
              _CountdownRingBadge(
                label: badgeText,
                progress: progress,
                ringColor: liveColor,
                trackColor: liveColor.withValues(alpha: 0.24),
                textColor: liveColor,
              ),
            ],
          ],
        ),
        if (isActiveLive && widget.isMe && widget.onStopLive != null) ...[
          const SizedBox(height: MekaarSpacing.sm),
          Semantics(
            button: true,
            excludeSemantics: true,
            label: 'Berhenti berbagi lokasi live',
            onTap: () {
              HapticService.trigger(MekaarHapticIntent.warning);
              widget.onStopLive!();
            },
            child: InkWell(
              onTap: () {
                HapticService.trigger(MekaarHapticIntent.warning);
                widget.onStopLive!();
              },
              borderRadius: BorderRadius.circular(MekaarRadius.sm),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: MekaarSpacing.md,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: widget.isMe
                      ? Colors.white.withValues(alpha: 0.16)
                      : MekaarColors.sosCoral.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(MekaarRadius.sm),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      SolarIconsOutline.stopCircle,
                      size: 14,
                      color: widget.isMe ? Colors.white : MekaarColors.sosCoral,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Berhenti Berbagi',
                      style: MekaarTypography.labelSM.copyWith(
                        fontSize: 12,
                        color: widget.isMe ? Colors.white : MekaarColors.sosCoral,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _CountdownRingBadge extends StatelessWidget {
  final String label;
  final double progress;
  final Color ringColor;
  final Color trackColor;
  final Color textColor;

  const _CountdownRingBadge({
    required this.label,
    required this.progress,
    required this.ringColor,
    required this.trackColor,
    required this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 34,
      height: 34,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CircularProgressIndicator(
            value: progress,
            strokeWidth: 2.5,
            backgroundColor: trackColor,
            valueColor: AlwaysStoppedAnimation<Color>(ringColor),
          ),
          Text(
            label,
            style: MekaarTypography.caption.copyWith(
              fontSize: label.length >= 3 ? 9 : 11,
              fontWeight: FontWeight.w700,
              color: textColor,
            ),
          ),
        ],
      ),
    );
  }
}

class _CartographicGridPainter extends CustomPainter {
  final Color lineColor;

  const _CartographicGridPainter({required this.lineColor});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = lineColor
      ..strokeWidth = 1.0;

    const double step = 28;
    for (double x = step; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = step; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CartographicGridPainter oldDelegate) =>
      oldDelegate.lineColor != lineColor;
}
