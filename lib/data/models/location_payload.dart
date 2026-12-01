import 'dart:math' as math;

/// Deskripsi satu ubin peta OpenStreetMap beserta posisi relatifnya di viewport.
class OsmTilePlacement {
  final String url;
  final double left;
  final double top;
  final double size;

  const OsmTilePlacement({
    required this.url,
    required this.left,
    required this.top,
    required this.size,
  });
}

/// Representasi terstruktur konten pesan [MessageType.location].
///
/// Mendukung kompatibilitas mundur penuh dengan format lama:
/// - Statis: `"lat, lon"`
/// - Live lama: `"LIVE:lat,lon:secs"`
/// - Live baru: `"LIVE:lat,lon:secs:endEpochMs:updatedEpochMs"`
class LocationPayload {
  final double latitude;
  final double longitude;
  final bool isLive;
  final int? legacyRemainingSeconds;
  final DateTime? expiresAtUtc;
  final DateTime? lastUpdatedAtUtc;

  const LocationPayload({
    required this.latitude,
    required this.longitude,
    this.isLive = false,
    this.legacyRemainingSeconds,
    this.expiresAtUtc,
    this.lastUpdatedAtUtc,
  });

  /// Mengurai string isi pesan lokasi menjadi [LocationPayload].
  /// Mengembalikan `null` jika format koordinat tidak valid.
  static LocationPayload? tryParse(
    String content, {
    DateTime? messageCreatedAt,
  }) {
    final trimmed = content.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('LIVE:')) {
      final parts = trimmed.substring(5).split(':');
      if (parts.isEmpty) return null;
      final coords = _parseLatLng(parts[0]);
      if (coords == null) return null;

      final legacySecs = parts.length >= 2 ? int.tryParse(parts[1].trim()) : null;
      final endMs = parts.length >= 3 ? int.tryParse(parts[2].trim()) : null;
      final updatedMs =
          parts.length >= 4 ? int.tryParse(parts[3].trim()) : null;

      DateTime? expiresAt;
      if (endMs != null && endMs > 0) {
        expiresAt = DateTime.fromMillisecondsSinceEpoch(endMs, isUtc: true);
      } else if (legacySecs != null && messageCreatedAt != null) {
        expiresAt = messageCreatedAt.toUtc().add(Duration(seconds: legacySecs));
      }

      DateTime? updatedAt;
      if (updatedMs != null && updatedMs > 0) {
        updatedAt = DateTime.fromMillisecondsSinceEpoch(updatedMs, isUtc: true);
      } else {
        updatedAt = messageCreatedAt?.toUtc();
      }

      return LocationPayload(
        latitude: coords.$1,
        longitude: coords.$2,
        isLive: true,
        legacyRemainingSeconds: legacySecs,
        expiresAtUtc: expiresAt,
        lastUpdatedAtUtc: updatedAt,
      );
    }

    final coords = _parseLatLng(trimmed);
    if (coords == null) return null;
    return LocationPayload(
      latitude: coords.$1,
      longitude: coords.$2,
      isLive: false,
      lastUpdatedAtUtc: messageCreatedAt?.toUtc(),
    );
  }

  static (double, double)? _parseLatLng(String raw) {
    final split = raw.split(',');
    if (split.length < 2) return null;
    final lat = double.tryParse(split[0].trim());
    final lon = double.tryParse(split[1].trim());
    if (lat == null || lon == null) return null;
    if (lat.isNaN || lon.isNaN || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
      return null;
    }
    return (lat, lon);
  }

  /// Format payload lokasi statis standar `"lat, lon"`.
  static String formatStatic(double lat, double lng) => '$lat, $lng';

  /// Format payload Live Location kompatibel mundur (`LIVE:lat,lng:secs:endMs:updatedMs`).
  static String formatLive({
    required double lat,
    required double lng,
    required DateTime expiresAtUtc,
    required DateTime updatedAtUtc,
  }) {
    final endUtc = expiresAtUtc.toUtc();
    final updUtc = updatedAtUtc.toUtc();
    final remainingSecs = endUtc.difference(updUtc).inSeconds.clamp(0, 86400);
    return 'LIVE:$lat,$lng:$remainingSecs:'
        '${endUtc.millisecondsSinceEpoch}:${updUtc.millisecondsSinceEpoch}';
  }

  /// Menghitung sisa durasi Live Location pada [nowUtc].
  Duration remainingAt(DateTime nowUtc) {
    if (!isLive) return Duration.zero;
    if (expiresAtUtc != null) {
      final diff = expiresAtUtc!.difference(nowUtc.toUtc());
      return diff.isNegative ? Duration.zero : diff;
    }
    final secs = legacyRemainingSeconds ?? 0;
    return Duration(seconds: secs > 0 ? secs : 0);
  }

  /// True bila Live Location telah habis waktunya atau dihentikan (`secs == 0`).
  bool isExpiredAt(DateTime nowUtc) {
    if (!isLive) return false;
    if (legacyRemainingSeconds != null && legacyRemainingSeconds! <= 0) {
      return true;
    }
    return remainingAt(nowUtc) <= Duration.zero;
  }

  /// Teks ringkas countdown ala Telegram (`"7j"`, `"15"`, `"<1m"`).
  static String formatCountdownBadge(Duration remaining) {
    if (remaining <= Duration.zero) return '0';
    if (remaining.inMinutes >= 60) {
      final hours = (remaining.inMinutes / 60).ceil();
      return '${hours}j';
    }
    if (remaining.inSeconds < 60) return '<1m';
    final mins = (remaining.inSeconds / 60).ceil();
    return '$mins';
  }

  /// Ambang default usia pembaruan sebelum koordinat dianggap basi (5 menit).
  static const Duration defaultStaleThreshold = Duration(minutes: 5);

  /// True bila [updatedAtUtc] sudah melampaui [threshold] terhadap [nowUtc].
  static bool isTimestampStale(
    DateTime? updatedAtUtc,
    DateTime nowUtc, {
    Duration threshold = defaultStaleThreshold,
  }) {
    if (updatedAtUtc == null) return false;
    return nowUtc.toUtc().difference(updatedAtUtc.toUtc()) >= threshold;
  }

  /// True bila pesan Live Location memiliki pembaruan terakhir yang melewati ambang basi.
  bool isStaleAt(
    DateTime nowUtc, {
    Duration threshold = defaultStaleThreshold,
  }) {
    if (!isLive) return false;
    return isTimestampStale(lastUpdatedAtUtc, nowUtc, threshold: threshold);
  }

  /// Label pembaruan manusiawi ("Diperbarui baru saja", "Diperbarui 2 mnt lalu").
  static String formatLastUpdated(DateTime? updatedAtUtc, DateTime nowUtc) {
    if (updatedAtUtc == null) return 'Diperbarui baru saja';
    final diff = nowUtc.toUtc().difference(updatedAtUtc.toUtc());
    if (diff.isNegative || diff.inSeconds < 45) {
      return 'Diperbarui baru saja';
    }
    if (diff.inMinutes < 60) {
      return 'Diperbarui ${diff.inMinutes.clamp(1, 59)} mnt lalu';
    }
    return 'Diperbarui ${diff.inHours} jam lalu';
  }

  /// Menghitung daftar ubin OSM (256×256 px) yang tampak pada viewport berukuran
  /// [viewportWidth] × [viewportHeight] dengan titik koordinat tepat di tengah kartu.
  static List<OsmTilePlacement> computeTilePlacements({
    required double latitude,
    required double longitude,
    required double viewportWidth,
    required double viewportHeight,
    int zoom = 16,
    double tileSize = 256.0,
  }) {
    final safeLat = latitude.clamp(-85.05112878, 85.05112878).toDouble();
    final safeLon = ((longitude + 180.0) % 360.0 + 360.0) % 360.0 - 180.0;
    final n = math.pow(2.0, zoom).toDouble();
    final tileCount = 1 << zoom;

    final exactX = (safeLon + 180.0) / 360.0 * n;
    final latRad = safeLat * math.pi / 180.0;
    final exactY =
        (1.0 - math.log(math.tan(latRad) + 1.0 / math.cos(latRad)) / math.pi) /
        2.0 *
        n;

    final centerTileX = exactX.floor();
    final centerTileY = exactY.floor();

    final placements = <OsmTilePlacement>[];
    for (var dy = -1; dy <= 1; dy++) {
      final ty = centerTileY + dy;
      if (ty < 0 || ty >= tileCount) continue;

      for (var dx = -1; dx <= 1; dx++) {
        final rawTx = centerTileX + dx;
        final wrappedTx = ((rawTx % tileCount) + tileCount) % tileCount;
        final left = viewportWidth / 2.0 - (exactX - rawTx) * tileSize;
        final top = viewportHeight / 2.0 - (exactY - ty) * tileSize;

        final visibleX = left + tileSize > 0 && left < viewportWidth;
        final visibleY = top + tileSize > 0 && top < viewportHeight;
        if (!visibleX || !visibleY) continue;

        placements.add(
          OsmTilePlacement(
            url: 'https://tile.openstreetmap.org/$zoom/$wrappedTx/$ty.png',
            left: left,
            top: top,
            size: tileSize,
          ),
        );
      }
    }
    return placements;
  }
}
