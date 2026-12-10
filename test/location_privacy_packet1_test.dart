import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mekaar_chat/data/services/nominatim_service.dart';

void main() {
  group('LK-01: Minimasi Nominatim & kontrol eksplisit pihak ketiga', () {
    test('NominatimService.reverseGeocode membulatkan koordinat ke 3 desimal (~110m) & zoom 15', () async {
      Uri? capturedUri;
      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        return http.Response(
          jsonEncode({
            'address': {
              'suburb': 'Menteng',
              'city': 'Jakarta Pusat',
            },
          }),
          200,
        );
      });

      final service = NominatimService(client: mockClient);
      final label = await service.reverseGeocode(-6.194412, 106.822918);

      expect(capturedUri, isNotNull);
      expect(capturedUri!.queryParameters['lat'], '-6.194');
      expect(capturedUri!.queryParameters['lon'], '106.823');
      expect(capturedUri!.queryParameters['zoom'], '15');
      expect(label, 'Menteng');
      service.dispose();
    });

    test('location_map_screen hanya memanggil reverseGeocode atas ketukan eksplisit', () {
      final source = File(
        'lib/features/map/screens/location_map_screen.dart',
      ).readAsStringSync();

      final initStart = source.indexOf('void initState()');
      final disposeStart = source.indexOf('void dispose()');
      expect(initStart, greaterThanOrEqualTo(0));
      expect(disposeStart, greaterThan(initStart));
      final initBody = source.substring(initStart, disposeStart);
      expect(initBody, isNot(contains('_resolveAddress(')));

      final followStart = source.indexOf('void _followLiveCoordinate(');
      final buildStart = source.indexOf('Widget build(BuildContext context)');
      expect(followStart, greaterThanOrEqualTo(0));
      expect(buildStart, greaterThan(followStart));
      final followBody = source.substring(followStart, buildStart);
      expect(followBody, isNot(contains('_resolveAddress(')));

      expect(source, contains("'Lihat Alamat'"));
    });

    test('chat_location_picker_sheet tidak melakukan auto reverse-geocode saat buka atau geser pin', () {
      final source = File(
        'lib/features/chat/widgets/chat_location_picker_sheet.dart',
      ).readAsStringSync();

      expect(source, isNot(contains('_scheduleReverseGeocode')));
      expect(source, contains('_resolveAddressManually'));
      expect(source, contains("'Lihat Nama Area'"));
    });

    test('location_bubble_card tidak memuat tile OSM via jaringan di preview bubble chat', () {
      final source = File(
        'lib/core/widgets/bubbles/location_bubble_card.dart',
      ).readAsStringSync();

      expect(source, isNot(contains('Image.network(')));
      expect(source, isNot(contains('computeTilePlacements(')));
      expect(source, isNot(contains('tile.openstreetmap.org')));
    });
  });

  group('LK-03, LK-04, LK-08: Hardening SQL Teman Sekitar (migrasi 139)', () {
    test('migrasi 139 menerapkan strict opt-in, rate-limit, anti-trilaterasi, & pg_cron cleanup', () {
      final sql = File(
        'supabase/migrations/139_nearby_privacy_hardening.sql',
      ).readAsStringSync();

      // LK-04: tidak lagi menyisipkan enabled=true secara otomatis
      expect(sql, isNot(contains("VALUES (v_caller_id, true, 'contacts_only'")));
      expect(sql, contains('IF NOT FOUND OR v_caller_enabled IS DISTINCT FROM true THEN'));
      expect(sql, contains('INNER JOIN public.nearby_sharing_prefs prefs'));

      // LK-03: rate limit + penghapusan band <0.5km bagi non-kontak mode everyone
      expect(sql, contains('CREATE TABLE IF NOT EXISTS public.nearby_rpc_rate_limits'));
      expect(sql, contains("INTERVAL '15 seconds'"));
      expect(sql, contains('window_call_count >= 20'));
      expect(sql, contains("WHEN d.dist_km < 0.5 AND d.caller_is_contact THEN 'very_close'"));
      expect(sql, contains('(g.expires_at IS NULL OR g.expires_at > now())'));

      // LK-08: pg_cron cleanup terjadwal 15 menit untuk ping > 1 jam
      expect(sql, contains('CREATE OR REPLACE FUNCTION public.cleanup_expired_nearby_pings'));
      expect(sql, contains('cleanup_expired_nearby_pings_job'));
    });
  });
}
