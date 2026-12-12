import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:solar_icons/solar_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/colors.dart';
import '../../../core/constants/dimensions.dart';
import '../../../core/constants/icons.dart';
import '../../../core/constants/shadows.dart';
import '../../../core/constants/typography.dart';
import '../../../core/services/haptic_service.dart';
import '../../../core/widgets/custom_app_bar.dart';
import '../../../core/widgets/custom_card.dart';
import '../../../core/widgets/mekaar_badge.dart';
import '../../../core/widgets/mekaar_dialog.dart';
import '../../../core/widgets/mekaar_scaffold.dart';
import '../../../core/widgets/mekaar_snackbar.dart';
import '../../../data/models/location_payload.dart';
import '../../../data/models/message_model.dart';
import '../../../data/services/nominatim_service.dart';
import '../../chat/providers/chat_provider.dart';

/// Layar detail peta untuk lokasi terbagikan maupun pelacakan *Lokasi Live* real-time.
class LocationMapScreen extends ConsumerStatefulWidget {
  final double latitude;
  final double longitude;
  final String? locationName;
  final String? roomId;
  final String? messageId;
  final bool isLive;
  final bool isMe;
  final String? senderName;
  final DateTime? lastUpdatedAtUtc;

  const LocationMapScreen({
    super.key,
    required this.latitude,
    required this.longitude,
    this.locationName,
    this.roomId,
    this.messageId,
    this.isLive = false,
    this.isMe = false,
    this.senderName,
    this.lastUpdatedAtUtc,
  });

  @override
  ConsumerState<LocationMapScreen> createState() => _LocationMapScreenState();
}

class _LocationMapScreenState extends ConsumerState<LocationMapScreen> {
  static final DateFormat _clockFormat = DateFormat('HH:mm');
  final MapController _mapController = MapController();
  final NominatimService _nominatim = NominatimService();

  String? _resolvedAddress;
  bool _isResolvingAddress = false;
  double? _lastGeocodedLat;
  double? _lastGeocodedLon;
  double? _lastCenteredLat;
  double? _lastCenteredLon;
  Timer? _tickTimer;

  @override
  void initState() {
    super.initState();
    _lastCenteredLat = widget.latitude;
    _lastCenteredLon = widget.longitude;
    if (widget.isLive || widget.lastUpdatedAtUtc != null) {
      _tickTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _nominatim.dispose();
    _mapController.dispose();
    super.dispose();
  }

  Future<void> _resolveAddress(double lat, double lon) async {
    if (_isResolvingAddress) return;
    if (_lastGeocodedLat != null && _lastGeocodedLon != null) {
      const distanceCalc = Distance();
      final meters = distanceCalc.as(
        LengthUnit.Meter,
        LatLng(_lastGeocodedLat!, _lastGeocodedLon!),
        LatLng(lat, lon),
      );
      if (meters < 25 && _resolvedAddress != null) return;
    }
    if (mounted) setState(() => _isResolvingAddress = true);
    _lastGeocodedLat = lat;
    _lastGeocodedLon = lon;
    final address = await _nominatim.reverseGeocode(lat, lon);
    if (!mounted) return;
    setState(() {
      _isResolvingAddress = false;
      if (address != null) _resolvedAddress = address;
    });
  }

  void _followLiveCoordinate(double lat, double lon) {
    if (_lastCenteredLat == lat && _lastCenteredLon == lon) return;
    _lastCenteredLat = lat;
    _lastCenteredLon = lon;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        _mapController.move(LatLng(lat, lon), _mapController.camera.zoom);
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    double currentLat = widget.latitude;
    double currentLon = widget.longitude;
    LocationPayload? livePayload;

    if (widget.roomId != null && widget.messageId != null) {
      final messages =
          ref.watch(chatMessagesProvider(widget.roomId!)).valueOrNull ??
          const <Message>[];
      for (final msg in messages) {
        if (msg.id == widget.messageId) {
          final parsed = LocationPayload.tryParse(
            msg.content,
            messageCreatedAt: msg.createdAt,
          );
          if (parsed != null) {
            currentLat = parsed.latitude;
            currentLon = parsed.longitude;
            livePayload = parsed;
            if (parsed.isLive) {
              _followLiveCoordinate(currentLat, currentLon);
            }
          }
          break;
        }
      }
    }

    final nowUtc = DateTime.now().toUtc();
    final isLive = livePayload?.isLive ?? widget.isLive;
    final isExpired = isLive && (livePayload?.isExpiredAt(nowUtc) ?? false);
    final isActiveLive = isLive && !isExpired;
    final remaining = livePayload?.remainingAt(nowUtc) ?? Duration.zero;
    final centerPoint = LatLng(currentLat, currentLon);

    final effectiveUpdatedAtUtc =
        livePayload?.lastUpdatedAtUtc ?? widget.lastUpdatedAtUtc;
    final showFreshness =
        isActiveLive || (!isLive && effectiveUpdatedAtUtc != null);
    final isStale =
        showFreshness &&
        LocationPayload.isTimestampStale(effectiveUpdatedAtUtc, nowUtc);
    final freshnessLabel = LocationPayload.formatLastUpdated(
      effectiveUpdatedAtUtc,
      nowUtc,
    );

    final subtitle = isLive
        ? (isActiveLive
              ? '${isStale ? 'Lokasi mungkin tidak akurat • ' : ''}$freshnessLabel'
                    '${livePayload?.expiresAtUtc != null ? ' • Hingga ${_clockFormat.format(livePayload!.expiresAtUtc!.toLocal())}' : ''}'
              : 'Berbagi lokasi live berakhir')
        : (effectiveUpdatedAtUtc != null
              ? '${isStale ? 'Lokasi mungkin tidak akurat • ' : ''}$freshnessLabel'
              : 'Lokasi terbagikan');

    final title = widget.locationName ??
        (isLive
            ? (widget.senderName != null && widget.senderName!.isNotEmpty
                  ? 'Lokasi Live — ${widget.senderName}'
                  : 'Lokasi Live')
            : 'Lokasi Terbagikan');

    final markerColor = isStale
        ? MekaarColors.textMutedOf(context)
        : (isActiveLive
              ? MekaarColors.guardianTeal
              : (isLive ? MekaarColors.textMutedOf(context) : MekaarColors.sosRed));

    return MekaarScaffold(
      appBar: CustomAppBar(
        title: title,
        subtitle: subtitle,
      ),
      body: Column(
        children: [
          // Peta interaktif OSM
          Expanded(
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: centerPoint,
                    initialZoom: 16.5,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.mekaar.app',
                    ),
                    RichAttributionWidget(
                      attributions: [
                        TextSourceAttribution(
                          '© OpenStreetMap contributors',
                          onTap: () => launchUrl(
                            Uri.parse('https://www.openstreetmap.org/copyright'),
                          ),
                        ),
                      ],
                    ),
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: centerPoint,
                          width: showFreshness ? 220 : 64,
                          height: showFreshness ? 116 : 64,
                          child: Stack(
                            alignment: Alignment.center,
                            clipBehavior: Clip.none,
                            children: [
                              Container(
                                width: 46,
                                height: 46,
                                decoration: BoxDecoration(
                                  color: markerColor.withValues(
                                    alpha: isStale ? 0.14 : 0.22,
                                  ),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  color: markerColor,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 2.5,
                                  ),
                                  boxShadow: MekaarShadows.floating,
                                ),
                                child: Icon(
                                  isLive
                                      ? SolarIconsBold.gps
                                      : MekaarIcons.location,
                                  color: Colors.white,
                                  size: 16,
                                ),
                              ),
                              if (showFreshness)
                                Positioned(
                                  top: 84,
                                  child: MekaarBadge(
                                    label: isStale
                                        ? 'Lokasi mungkin tidak akurat'
                                        : freshnessLabel,
                                    color: isStale
                                        ? MekaarColors.warnAmber
                                        : markerColor,
                                    backgroundColor: MekaarColors.surfaceOf(
                                      context,
                                    ).withValues(alpha: 0.94),
                                    icon: isStale
                                        ? SolarIconsOutline.dangerTriangle
                                        : SolarIconsOutline.clockSquare,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                // Tombol pusatkan ulang ke pin lokasi
                Positioned(
                  right: MekaarSpacing.lg,
                  bottom: MekaarSpacing.lg,
                  child: Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: 'Pusatkan ke pin lokasi',
                    onTap: () {
                      HapticService.trigger(MekaarHapticIntent.selection);
                      _mapController.move(centerPoint, 16.5);
                    },
                    child: Material(
                      color: MekaarColors.surfaceOf(context),
                      shape: const CircleBorder(),
                      elevation: 3,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () {
                          HapticService.trigger(MekaarHapticIntent.selection);
                          _mapController.move(centerPoint, 16.5);
                        },
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Icon(
                            SolarIconsBold.gps,
                            size: 20,
                            color: MekaarColors.accentOf(context),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Kartu info & aksi bawah
          CustomCard(
            borderRadius: MekaarRadius.lg,
            margin: EdgeInsets.zero,
            padding: const EdgeInsets.fromLTRB(
              MekaarSpacing.xl,
              MekaarSpacing.lg,
              MekaarSpacing.xl,
              MekaarSpacing.xl,
            ),
            child: SafeArea(
              top: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        isLive ? SolarIconsBold.gps : MekaarIcons.location,
                        color: markerColor,
                        size: 22,
                      ),
                      const SizedBox(width: MekaarSpacing.sm),
                      Expanded(
                        child: Text(
                          _resolvedAddress ??
                              (widget.locationName ?? 'Koordinat Lokasi'),
                          style: MekaarTypography.headingSM.copyWith(
                            color: MekaarColors.textPrimaryOf(context),
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isActiveLive && remaining > Duration.zero) ...[
                        const SizedBox(width: MekaarSpacing.sm),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: MekaarColors.safeTextOf(
                              context,
                            ).withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(
                              MekaarRadius.pill,
                            ),
                          ),
                          child: Text(
                            LocationPayload.formatCountdownBadge(remaining),
                            style: MekaarTypography.labelSM.copyWith(
                              color: MekaarColors.safeTextOf(context),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: MekaarSpacing.xs),
                  Text(
                    '${currentLat.toStringAsFixed(6)}, ${currentLon.toStringAsFixed(6)}',
                    style: MekaarTypography.caption.copyWith(
                      color: MekaarColors.textSecondaryOf(context),
                    ),
                  ),
                  const SizedBox(height: MekaarSpacing.xs),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        foregroundColor: MekaarColors.accentOf(context),
                      ),
                      onPressed: _isResolvingAddress
                          ? null
                          : () => _resolveAddress(currentLat, currentLon),
                      icon: Icon(
                        MekaarIcons.location,
                        size: 16,
                        color: MekaarColors.accentOf(context),
                      ),
                      label: Text(
                        _isResolvingAddress
                            ? 'Mencari nama area...'
                            : 'Lihat Alamat',
                        style: MekaarTypography.labelSM.copyWith(
                          color: MekaarColors.accentOf(context),
                        ),
                      ),
                    ),
                  ),
                  if (showFreshness) ...[
                    const SizedBox(height: MekaarSpacing.sm),
                    MekaarBadge(
                      label: isStale
                          ? 'Lokasi mungkin tidak akurat • $freshnessLabel'
                          : freshnessLabel,
                      color: isStale
                          ? MekaarColors.warnAmber
                          : MekaarColors.safeTextOf(context),
                      icon: isStale
                          ? SolarIconsOutline.dangerTriangle
                          : SolarIconsOutline.clockSquare,
                    ),
                  ],
                  const SizedBox(height: MekaarSpacing.lg),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(MekaarIcons.copy, size: 18),
                          label: const Text('Salin Koordinat'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: MekaarColors.textPrimaryOf(context),
                            side: BorderSide(
                              color: MekaarColors.borderOf(context),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                MekaarRadius.base,
                              ),
                            ),
                          ),
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: '$currentLat, $currentLon'),
                            );
                            MekaarSnackbar.success(
                              context,
                              'Koordinat berhasil disalin!',
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: MekaarSpacing.md),
                      Expanded(
                        child: ElevatedButton.icon(
                          icon: const Icon(MekaarIcons.directions, size: 18),
                          label: const Text('Rute Navigasi'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: MekaarColors.accentOf(context),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                MekaarRadius.base,
                              ),
                            ),
                          ),
                          onPressed: () => _openExternalMap(
                            context,
                            currentLat,
                            currentLon,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (isActiveLive &&
                      widget.isMe &&
                      widget.messageId != null) ...[
                    const SizedBox(height: MekaarSpacing.sm),
                    SizedBox(
                      width: double.infinity,
                      child: TextButton.icon(
                        onPressed: () async {
                          HapticService.trigger(MekaarHapticIntent.warning);
                          final choice =
                              await MekaarDialog.showStopLiveLocationDialog(
                            context: context,
                          );
                          if (choice == null || !context.mounted) return;
                          final actions = ref.read(chatActionsProvider);
                          if (choice == StopLiveLocationAction.stopAndDelete) {
                            await actions.deleteMessageForEveryone(
                              widget.messageId!,
                              roomId: widget.roomId,
                            );
                            if (context.mounted) {
                              MekaarSnackbar.info(
                                context,
                                'Berbagi lokasi dihentikan dan pesan lokasi dihapus.',
                              );
                              Navigator.pop(context);
                            }
                            return;
                          }
                          await actions.endLiveLocationMessage(
                            messageId: widget.messageId!,
                            latitude: currentLat,
                            longitude: currentLon,
                          );
                          if (context.mounted) {
                            MekaarSnackbar.info(
                              context,
                              'Berbagi lokasi live dihentikan. Titik terakhir tetap tersimpan di riwayat chat.',
                            );
                          }
                        },
                        icon: Icon(
                          SolarIconsOutline.stopCircle,
                          size: 18,
                          color: MekaarColors.sosCoral,
                        ),
                        label: Text(
                          'Berhenti Berbagi Lokasi',
                          style: MekaarTypography.labelLG.copyWith(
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
        ],
      ),
    );
  }

  Future<void> _openExternalMap(
    BuildContext context,
    double lat,
    double lon,
  ) async {
    HapticService.trigger(MekaarHapticIntent.selection);

    final geoUri = Uri.parse('geo:$lat,$lon?q=$lat,$lon');
    try {
      final launched = await launchUrl(
        geoUri,
        mode: LaunchMode.externalApplication,
      );
      if (launched) return;
    } catch (_) {}

    final googleMapsUri = Uri.parse(
      'https://www.google.com/maps/search/?api=1&query=$lat,$lon',
    );
    try {
      final launched = await launchUrl(
        googleMapsUri,
        mode: LaunchMode.externalApplication,
      );
      if (launched) return;
    } catch (_) {}

    final osmUri = Uri.parse(
      'https://www.openstreetmap.org/?mlat=$lat&mlon=$lon#map=17/$lat/$lon',
    );
    try {
      await launchUrl(osmUri, mode: LaunchMode.platformDefault);
    } catch (_) {
      if (context.mounted) {
        MekaarSnackbar.error(
          context,
          'Tidak dapat membuka aplikasi peta eksternal.',
        );
      }
    }
  }
}
