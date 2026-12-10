import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

/// Hasil satu saran pencarian lokasi dari Nominatim.
class GeocodingResult {
  final String label;
  final double latitude;
  final double longitude;

  const GeocodingResult({
    required this.label,
    required this.latitude,
    required this.longitude,
  });

  LatLng get location => LatLng(latitude, longitude);
}

/// Klien geocoding Nominatim (OpenStreetMap).
///
/// Catatan kepatuhan (usage policy Nominatim):
/// - Wajib header User-Agent yang mengidentifikasi aplikasi.
/// - Maksimal 1 permintaan/detik — pemanggil WAJIB melakukan debounce
///   di sisi UI (lihat `LocationPickerScreen`, debounce 400ms).
/// - Instance publik tidak didesain untuk traffic produksi tinggi;
///   bila traffic besar, migrasi ke self-hosted/berbayar.
class NominatimService {
  static const String _baseUrl = 'https://nominatim.openstreetmap.org/search';
  static const String _reverseUrl = 'https://nominatim.openstreetmap.org/reverse';
  static const String _userAgent = 'com.mekaar.app';
  /// Presisi 3 desimal (~110 m) untuk membatasi kebocoran koordinat eksak ke Nominatim (`LK-01`).
  static const int reversePrecisionDecimals = 3;
  static final Map<String, String> _reverseCache = <String, String>{};

  final http.Client _client;

  NominatimService({http.Client? client}) : _client = client ?? http.Client();

  /// Cari lokasi berdasarkan query teks.
  /// Dibatasi Indonesia (`countrycodes=id`) dan berbahasa Indonesia
  /// (`accept-language=id`) sesuai kebutuhan produk.
  Future<List<GeocodingResult>> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];

    final uri = Uri.parse(_baseUrl).replace(queryParameters: {
      'q': trimmed,
      'format': 'jsonv2',
      'limit': '5',
      'addressdetails': '0',
      'countrycodes': 'id',
      'accept-language': 'id',
    });

    try {
      final response = await _client
          .get(uri, headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 8));

      if (response.statusCode != 200) return [];

      final List<dynamic> data = jsonDecode(response.body) as List<dynamic>;
      return data
          .map((item) {
            final map = item as Map<String, dynamic>;
            final lat = double.tryParse(map['lat'] as String? ?? '');
            final lon = double.tryParse(map['lon'] as String? ?? '');
            if (lat == null || lon == null) return null;
            return GeocodingResult(
              label: (map['display_name'] as String? ?? '').trim(),
              latitude: lat,
              longitude: lon,
            );
          })
          .whereType<GeocodingResult>()
          .toList();
    } catch (_) {
      // Gagal jaringan / timeout / rate-limit: kembalikan kosong,
      // UI cukup menampilkan "tidak ada hasil".
      return [];
    }
  }

  /// Cari nama area singkat dari koordinat perkiraan (3 desimal, ~110 m)
  /// via Nominatim atas permintaan eksplisit pengguna (`LK-01`).
  Future<String?> reverseGeocode(double latitude, double longitude) async {
    final coarseLat = latitude.toStringAsFixed(reversePrecisionDecimals);
    final coarseLon = longitude.toStringAsFixed(reversePrecisionDecimals);
    final cacheKey = '$coarseLat,$coarseLon';
    final cached = _reverseCache[cacheKey];
    if (cached != null) return cached;

    final uri = Uri.parse(_reverseUrl).replace(queryParameters: {
      'lat': coarseLat,
      'lon': coarseLon,
      'format': 'jsonv2',
      'zoom': '15',
      'addressdetails': '1',
      'accept-language': 'id',
    });

    try {
      final response = await _client
          .get(uri, headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;

      final address = decoded['address'];
      final parts = <String>[];
      if (address is Map<String, dynamic>) {
        final street =
            (address['road'] ??
                    address['pedestrian'] ??
                    address['residential'] ??
                    address['amenity'] ??
                    address['building'])
                as String?;
        final houseNumber = address['house_number'] as String?;
        final area =
            (address['suburb'] ??
                    address['village'] ??
                    address['neighbourhood'] ??
                    address['city_district'] ??
                    address['town'] ??
                    address['city'])
                as String?;

        if (street != null && street.trim().isNotEmpty) {
          parts.add(
            houseNumber != null && houseNumber.trim().isNotEmpty
                ? '${street.trim()} No. ${houseNumber.trim()}'
                : street.trim(),
          );
        }
        if (area != null && area.trim().isNotEmpty && !parts.contains(area.trim())) {
          parts.add(area.trim());
        }
      }

      final displayName = (decoded['display_name'] as String? ?? '').trim();
      final resolved = parts.isNotEmpty
          ? parts.join(', ')
          : (displayName.isNotEmpty ? displayName : null);

      if (resolved != null) {
        if (_reverseCache.length >= 64) {
          _reverseCache.remove(_reverseCache.keys.first);
        }
        _reverseCache[cacheKey] = resolved;
      }
      return resolved;
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    _client.close();
  }
}
