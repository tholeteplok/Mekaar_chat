import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mekaar_chat/core/widgets/bubbles/location_bubble_card.dart';
import 'package:mekaar_chat/core/widgets/mekaar_live_location_banner.dart';
import 'package:mekaar_chat/data/models/location_payload.dart';
import 'package:mekaar_chat/features/chat/widgets/chat_location_picker_sheet.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID', null);
  });

  group('LocationPayload Parsing & Formatting (UTC-Agnostic)', () {
    test('tryParse memparsing koordinat statis dengan presisi', () {
      final created = DateTime.utc(2026, 12, 1, 3, 0, 0);
      final payload = LocationPayload.tryParse(
        '-6.2088, 106.8456',
        messageCreatedAt: created,
      );

      expect(payload, isNotNull);
      expect(payload!.isLive, isFalse);
      expect(payload.latitude, closeTo(-6.2088, 0.0001));
      expect(payload.longitude, closeTo(106.8456, 0.0001));
    });

    test('tryParse menolak input koordinat rusak atau di luar rentang', () {
      expect(LocationPayload.tryParse(''), isNull);
      expect(LocationPayload.tryParse('abc,def'), isNull);
      expect(LocationPayload.tryParse('95.0, 106.8'), isNull);
      expect(LocationPayload.tryParse('-6.2, 200.0'), isNull);
    });

    test('tryParse kompatibel dengan format live lama LIVE:lat,lon:secs', () {
      final created = DateTime.utc(2026, 12, 1, 3, 0, 0);
      final payload = LocationPayload.tryParse(
        'LIVE:-6.2088,106.8456:299',
        messageCreatedAt: created,
      );

      expect(payload, isNotNull);
      expect(payload!.isLive, isTrue);
      expect(
        payload.expiresAtUtc,
        DateTime.utc(2026, 12, 1, 3, 4, 59),
      );
      expect(
        payload.isExpiredAt(DateTime.utc(2026, 12, 1, 3, 2, 0)),
        isFalse,
      );
      expect(
        payload.isExpiredAt(DateTime.utc(2026, 12, 1, 3, 5, 1)),
        isTrue,
      );
    });

    test('formatLive & tryParse menjaga backward-compat 3 segmen + epoch UTC', () {
      final updated = DateTime.utc(2026, 12, 1, 3, 0, 0);
      final expires = DateTime.utc(2026, 12, 1, 3, 15, 0);
      final formatted = LocationPayload.formatLive(
        lat: -6.2088,
        lng: 106.8456,
        expiresAtUtc: expires,
        updatedAtUtc: updated,
      );

      // Pastikan klien lama tetap melihat LIVE:lat,lon:900
      final legacyParts = formatted.split(':');
      expect(legacyParts[0], 'LIVE');
      expect(legacyParts[1], '-6.2088,106.8456');
      expect(legacyParts[2], '900');

      final parsed = LocationPayload.tryParse(formatted);
      expect(parsed, isNotNull);
      expect(parsed!.isLive, isTrue);
      expect(parsed.expiresAtUtc, expires);
      expect(parsed.lastUpdatedAtUtc, updated);
      expect(
        parsed.remainingAt(DateTime.utc(2026, 12, 1, 3, 5, 0)),
        const Duration(minutes: 10),
      );
    });

    test('formatCountdownBadge & formatLastUpdated menghasilkan teks manusiawi', () {
      expect(
        LocationPayload.formatCountdownBadge(const Duration(seconds: 35)),
        '<1m',
      );
      expect(
        LocationPayload.formatCountdownBadge(const Duration(minutes: 15)),
        '15',
      );
      expect(
        LocationPayload.formatCountdownBadge(const Duration(hours: 8)),
        '8j',
      );

      final now = DateTime.utc(2026, 12, 1, 4, 0, 0);
      expect(
        LocationPayload.formatLastUpdated(
          DateTime.utc(2026, 12, 1, 3, 59, 40),
          now,
        ),
        'Diperbarui baru saja',
      );
      expect(
        LocationPayload.formatLastUpdated(
          DateTime.utc(2026, 12, 1, 3, 55, 0),
          now,
        ),
        'Diperbarui 5 mnt lalu',
      );
    });

    test('computeTilePlacements menempatkan koordinat di viewport tengah kartu', () {
      final tiles = LocationPayload.computeTilePlacements(
        latitude: -6.2088,
        longitude: 106.8456,
        viewportWidth: 244,
        viewportHeight: 132,
        zoom: 16,
      );

      expect(tiles, isNotEmpty);
      expect(tiles.length, lessThanOrEqualTo(4));
      final coversCenter = tiles.any(
        (t) =>
            t.left <= 122 &&
            t.left + t.size >= 122 &&
            t.top <= 66 &&
            t.top + t.size >= 66,
      );
      expect(coversCenter, isTrue);

      final wrappedTiles = LocationPayload.computeTilePlacements(
        latitude: 0.0,
        longitude: 179.99,
        viewportWidth: 244,
        viewportHeight: 132,
        zoom: 16,
      );
      expect(wrappedTiles, isNotEmpty);
    });
  });

  group('Location UX Widgets (Bubble, Banner & Picker Sheet)', () {
    testWidgets('LocationBubbleCard statis merender preview peta dan tap callback', (
      tester,
    ) async {
      var tapped = false;
      const payload = LocationPayload(
        latitude: -6.2088,
        longitude: 106.8456,
        isLive: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocationBubbleCard(
              payload: payload,
              isMe: true,
              textColor: Colors.white,
              onTap: () => tapped = true,
            ),
          ),
        ),
      );

      expect(find.text('Lokasi Terbagikan'), findsOneWidget);
      expect(find.text('Ketuk untuk lihat rute & alamat'), findsOneWidget);
      expect(find.text('© OSM'), findsNothing);
      expect(find.byType(Image), findsNothing);

      await tester.tap(find.byType(LocationBubbleCard));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('LocationBubbleCard live aktif menampilkan countdown & tombol Berhenti', (
      tester,
    ) async {
      var stopped = false;
      final now = DateTime.now().toUtc();
      final payload = LocationPayload(
        latitude: -6.2088,
        longitude: 106.8456,
        isLive: true,
        expiresAtUtc: now.add(const Duration(minutes: 15)),
        lastUpdatedAtUtc: now,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocationBubbleCard(
              payload: payload,
              isMe: true,
              textColor: Colors.white,
              senderName: 'Budi',
              onTap: () {},
              onStopLive: () => stopped = true,
            ),
          ),
        ),
      );

      expect(find.text('LIVE'), findsOneWidget);
      expect(find.text('Lokasi Live'), findsOneWidget);
      expect(find.text('Berhenti Berbagi'), findsOneWidget);
      expect(find.textContaining('Diperbarui baru saja'), findsOneWidget);

      await tester.tap(find.text('Berhenti Berbagi'));
      await tester.pump();
      expect(stopped, isTrue);
    });

    testWidgets('LocationBubbleCard live berakhir merender status BERAKHIR tanpa tombol Berhenti', (
      tester,
    ) async {
      final now = DateTime.now().toUtc();
      final payload = LocationPayload(
        latitude: -6.2088,
        longitude: 106.8456,
        isLive: true,
        legacyRemainingSeconds: 0,
        expiresAtUtc: now.subtract(const Duration(minutes: 1)),
        lastUpdatedAtUtc: now.subtract(const Duration(minutes: 1)),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocationBubbleCard(
              payload: payload,
              isMe: true,
              textColor: Colors.white,
              onTap: () {},
              onStopLive: () {},
            ),
          ),
        ),
      );

      expect(find.text('BERAKHIR'), findsOneWidget);
      expect(find.text('Lokasi Live Berakhir'), findsOneWidget);
      expect(find.text('Berbagi lokasi telah selesai'), findsOneWidget);
      expect(find.text('Berhenti Berbagi'), findsNothing);
    });

    testWidgets('MekaarLiveLocationBanner merender status pengirim & aksi berhenti', (
      tester,
    ) async {
      var tapped = false;
      var stopped = false;
      final expires = DateTime.now().toUtc().add(const Duration(minutes: 15));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MekaarLiveLocationBanner(
              sharerLabel: 'Anda',
              expiresAtUtc: expires,
              canStop: true,
              onTap: () => tapped = true,
              onStop: () => stopped = true,
            ),
          ),
        ),
      );

      expect(find.text('Lokasi Live — Anda'), findsOneWidget);
      expect(find.textContaining('tersisa'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Hentikan berbagi lokasi live'));
      await tester.pump();
      expect(stopped, isTrue);

      await tester.tap(find.text('Lokasi Live — Anda'));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('ChatLocationPickerSheet menampilkan durasi 5m/15m/1j/8j & mengirim koordinat', (
      tester,
    ) async {
      double? sentLat;
      double? sentLng;

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () {
                    ChatLocationPickerSheet.show(
                      context: ctx,
                      chatId: 'room_1',
                      onSendLocation: ({latitude, longitude}) async {
                        sentLat = latitude;
                        sentLng = longitude;
                      },
                      onShareLiveLocation: (_) async {},
                    );
                  },
                  child: const Text('Buka Sheet'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Buka Sheet'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Bagikan Lokasi'), findsOneWidget);
      expect(find.text('Kirim Lokasi Ini'), findsOneWidget);
      expect(find.text('Bagikan Lokasi Live'), findsOneWidget);
      expect(find.text('5 mnt'), findsOneWidget);
      expect(find.text('15 mnt'), findsOneWidget);
      expect(find.text('1 jam'), findsOneWidget);
      expect(find.text('8 jam'), findsOneWidget);

      await tester.tap(find.text('Kirim Lokasi Ini'));
      await tester.pumpAndSettle();

      expect(sentLat, isNotNull);
      expect(sentLng, isNotNull);
    });
  });
}
