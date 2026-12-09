import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/data/repositories/sos_repository.dart';
import 'package:mekaar_chat/features/guardian/screens/sos_viewer_screen.dart';

void main() {
  final fixedNow = DateTime.utc(2026, 12, 9, 12, 0, 0);

  group('SG-03: isGuardianRelationActiveAt', () {
    test('aktif tanpa expiresAt dianggap aktif', () {
      expect(
        isGuardianRelationActiveAt(
          status: 'active',
          expiresAt: null,
          now: fixedNow,
        ),
        isTrue,
      );
    });

    test('aktif dengan expiresAt di masa depan dianggap aktif', () {
      expect(
        isGuardianRelationActiveAt(
          status: 'active',
          expiresAt: DateTime.utc(2026, 12, 9, 12, 5, 0),
          now: fixedNow,
        ),
        isTrue,
      );
    });

    test('aktif dengan expiresAt berzona waktu berbeda tetapi belum lewat tetap aktif', () {
      // 19:05:00+07:00 == 12:05:00Z (> 12:00:00Z)
      final wibFuture = DateTime.parse('2026-12-09T19:05:00+07:00');
      expect(
        isGuardianRelationActiveAt(
          status: 'active',
          expiresAt: wibFuture,
          now: fixedNow,
        ),
        isTrue,
      );
    });

    test('aktif dengan expiresAt tepat sama atau sudah lewat dianggap nonaktif', () {
      expect(
        isGuardianRelationActiveAt(
          status: 'active',
          expiresAt: fixedNow,
          now: fixedNow,
        ),
        isFalse,
      );
      expect(
        isGuardianRelationActiveAt(
          status: 'active',
          expiresAt: DateTime.utc(2026, 12, 9, 11, 59, 59),
          now: fixedNow,
        ),
        isFalse,
      );
    });

    test('status pending, broken, atau null selalu ditolak meski belum expired', () {
      final future = DateTime.utc(2026, 12, 10, 0, 0, 0);
      for (final status in ['pending', 'broken', 'revoked', null]) {
        expect(
          isGuardianRelationActiveAt(
            status: status,
            expiresAt: future,
            now: fixedNow,
          ),
          isFalse,
          reason: 'Status $status seharusnya ditolak',
        );
      }
    });
  });

  group('SG-04: canGuardianJoinSosMediaStream', () {
    test('menolak guardian GPS-only (video dan mic false/absen)', () {
      expect(
        canGuardianJoinSosMediaStream(
          status: 'active',
          expiresAt: null,
          permissions: {'gps': true, 'video': false, 'mic': false},
          now: fixedNow,
        ),
        isFalse,
      );
      expect(
        canGuardianJoinSosMediaStream(
          status: 'active',
          expiresAt: null,
          permissions: {'gps': true},
          now: fixedNow,
        ),
        isFalse,
      );
      expect(
        canGuardianJoinSosMediaStream(
          status: 'active',
          expiresAt: null,
          permissions: null,
          now: fixedNow,
        ),
        isFalse,
      );
    });

    test('mengizinkan guardian aktif belum expired dengan video atau mic true', () {
      final future = DateTime.utc(2026, 12, 9, 13, 0, 0);
      expect(
        canGuardianJoinSosMediaStream(
          status: 'active',
          expiresAt: future,
          permissions: {'gps': true, 'video': true, 'mic': false},
          now: fixedNow,
        ),
        isTrue,
      );
      expect(
        canGuardianJoinSosMediaStream(
          status: 'active',
          expiresAt: future,
          permissions: {'gps': true, 'video': false, 'mic': true},
          now: fixedNow,
        ),
        isTrue,
      );
    });

    test('menolak guardian walau video/mic true jika relasi sudah kedaluwarsa atau nonaktif', () {
      expect(
        canGuardianJoinSosMediaStream(
          status: 'active',
          expiresAt: DateTime.utc(2026, 12, 9, 11, 0, 0),
          permissions: {'gps': true, 'video': true, 'mic': true},
          now: fixedNow,
        ),
        isFalse,
      );
      expect(
        canGuardianJoinSosMediaStream(
          status: 'pending',
          expiresAt: null,
          permissions: {'gps': true, 'video': true, 'mic': true},
          now: fixedNow,
        ),
        isFalse,
      );
    });
  });

  group('Verifikasi struktural backend & client Wave 1 (SG-03, SG-04, SG-05, SG-12)', () {
    test('migrasi 137 berisi seluruh policy & trigger Wave 1', () {
      final sqlFile = File(
        'supabase/migrations/137_sos_guardian_trips_wave1_access_hardening.sql',
      );
      expect(sqlFile.existsSync(), isTrue);
      final sql = sqlFile.readAsStringSync();

      // SG-03 & SG-04 helper & policies
      expect(sql, contains('CREATE OR REPLACE FUNCTION public.is_active_unexpired_guardian'));
      expect(sql, contains('g.expires_at IS NULL OR g.expires_at > now()'));
      expect(sql, contains('"Guardians can view assigned active SOS sessions"'));
      expect(sql, contains('"Access location pings during active SOS"'));
      expect(sql, contains('s.id = location_pings.session_id'));
      expect(sql, isNot(contains('location_pings.user_id')));
      expect(sql, contains('"SOS stream participants can listen"'));
      expect(sql, contains('"SOS stream participants can send"'));
      expect(sql, contains("public.is_active_unexpired_guardian(s.user_id, auth.uid(), 'media')"));

      // SG-05 trip_permissions owner-only UPDATE + guard trigger
      expect(sql, contains('DROP POLICY IF EXISTS "trip_permissions_update_participant"'));
      expect(sql, contains('CREATE POLICY "trip_permissions_update_owner"'));
      expect(sql, contains('WITH CHECK (auth.uid() = user_id)'));
      expect(sql, contains('CREATE OR REPLACE FUNCTION public.guard_trip_permissions_update'));
      expect(sql, contains("OLD.status = 'cancelled_by_user' AND NEW.status = 'active'"));

      // SG-12 guardians direct UPDATE trigger
      expect(sql, contains('CREATE OR REPLACE FUNCTION public.guard_guardians_direct_update'));
      expect(sql, contains("current_user = 'authenticated'"));
      expect(sql, contains("NEW.status <> 'broken'"));
    });

    test('Edge Function send-push-notification memfilter guardians berdasarkan expires_at', () {
      final fnFile = File('supabase/functions/send-push-notification/index.ts');
      expect(fnFile.existsSync(), isTrue);
      final ts = fnFile.readAsStringSync();

      expect(ts, contains('.from("guardians")'));
      expect(ts, contains('.eq("status", "active")'));
      expect(ts, contains('expires_at.is.null,expires_at.gt.\${nowIso}'));
    });

    test('repository & listener Dart memfilter relasi guardian berdasarkan expires_at', () {
      final sosRepo = File('lib/data/repositories/sos_repository.dart').readAsStringSync();
      final listener = File('lib/features/chat/providers/sos_alert_listener.dart').readAsStringSync();
      final viewer = File('lib/features/guardian/screens/sos_viewer_screen.dart').readAsStringSync();

      expect(sosRepo, contains('expires_at.is.null,expires_at.gt.\$nowIso'));
      expect(listener, contains('expires_at.is.null,expires_at.gt.\$nowIso'));
      expect(viewer, contains('canGuardianJoinSosMediaStream('));
    });
  });
}
