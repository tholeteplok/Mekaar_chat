import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/core/constants/strings.dart';
import 'package:mekaar_chat/data/repositories/auth_repository.dart';
import 'package:mekaar_chat/data/services/supabase_service.dart';
import 'package:mekaar_chat/features/auth/providers/password_change_alert_listener.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeSupabaseService extends Fake implements SupabaseService {
  @override
  User? get currentUser => null;

  @override
  String? get currentUserId => null;
}

User _buildUser({
  required String id,
  required String email,
  List<UserIdentity>? identities,
  Map<String, dynamic> appMetadata = const {},
}) {
  return User(
    id: id,
    appMetadata: appMetadata,
    userMetadata: const {},
    aud: 'authenticated',
    email: email,
    createdAt: '2026-12-11T00:00:00Z',
    identities: identities,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Eksekusi Gelombang 5 (Paket E1) — Kontrak SQL, Edge Function, & Klien', () {
    test('T-E1-1..T-E1-3: Kontrak SQL Migration 149 & Probe SQL lengkap', () {
      final sql = File(
        'supabase/migrations/149_wave5_execution_account_and_reports_hardening.sql',
      ).readAsStringSync();

      expect(sql, contains('ADD CONSTRAINT messages_reply_to_id_fkey'));
      expect(sql, contains('ON DELETE SET NULL'));
      expect(sql, contains('CREATE OR REPLACE FUNCTION public.delete_account_atomic(p_user_id UUID)'));
      expect(sql, contains('RETURNS JSONB'));
      expect(sql, contains('LEGAL_HOLD_BLOCKED'));
      expect(sql, contains('ACTIVE_SOS_BLOCKED'));
      expect(sql, isNot(contains("RAISE EXCEPTION 'ACCOUNT_SUSPENDED")));
      expect(sql, contains('purge_media_paths'));
      expect(sql, contains('deleted_messages_count'));
      expect(sql, contains('preserved_hold_messages_count'));
      expect(sql, contains('CREATE OR REPLACE FUNCTION public.purge_anonymized_user_reports()'));
      expect(sql, contains("INTERVAL '12 months'"));
      expect(sql, contains('reporter_id IS NULL'));
      expect(sql, contains('reported_user_id IS NULL'));
      expect(sql, contains('purge_anonymized_user_reports_job'));
      expect(sql, contains('verify_suspended_user_password'));
      expect(sql, contains('resolve_suspended_user_by_email'));
      expect(sql, contains('REVOKE ALL ON FUNCTION public.delete_account_atomic(UUID) FROM PUBLIC, anon, authenticated'));
      expect(sql, contains('REVOKE ALL ON FUNCTION public.purge_anonymized_user_reports() FROM PUBLIC, anon, authenticated'));

      final probeSql = File(
        'supabase/probes/probe_eksekusi_gelombang5_e1_2026-12-11.sql',
      ).readAsStringSync();
      expect(probeSql, contains('BEGIN;'));
      expect(probeSql, contains('ROLLBACK;'));
      expect(probeSql, contains('delete_account_atomic'));
      expect(probeSql, contains('purge_anonymized_user_reports'));
    });

    test('T-E1-1, T-E1-2, T-E1-4: Edge Function delete-account mendukung JWKS Google, tersuspensi, & batch storage', () {
      final ts = File('supabase/functions/delete-account/index.ts').readAsStringSync();

      for (final line in ts.split('\n')) {
        expect(
          line.trimLeft().startsWith('#'),
          isFalse,
          reason: 'Komentar # tidak boleh dipakai di Deno TS: $line',
        );
      }

      expect(ts, contains('https://www.googleapis.com/oauth2/v3/certs'));
      expect(ts, contains('GOOGLE_WEB_CLIENT_ID'));
      expect(ts, contains('googleIdToken'));
      expect(ts, contains('suspendedDeletion'));
      expect(ts, contains('verify_suspended_user_password'));
      expect(ts, contains('resolve_suspended_user_by_email'));
      expect(ts, contains('purge_media_paths'));
      expect(ts, contains('.from("chat-media")'));
      expect(ts, contains('STORAGE_BATCH_SIZE = 100'));
      expect(ts, isNot(contains('ACCOUNT_SUSPENDED')));
    });

    test('T-E1-1: Copy deleteAccountConfirmMessage persis dengan Keputusan #2', () {
      expect(
        MekaarCopy.deleteAccountConfirmMessage,
        equals(
          'Pesan yang Anda kirim akan dihapus dari server Mekaar, kecuali pesan '
          'yang sedang ditahan untuk keperluan hukum. Salinan yang sudah diterima '
          'di perangkat lawan bicara tidak dapat ditarik.',
        ),
      );
    });

    test('T-E1-4: Deteksi provider membedakan Google-only vs email/dual-provider via user.identities', () {
      final repo = AuthRepository(_FakeSupabaseService());

      final googleOnly = _buildUser(
        id: 'u-google',
        email: 'g@example.com',
        identities: [
          const UserIdentity(
            id: 'sub-123',
            userId: 'u-google',
            identityData: {'sub': 'sub-123'},
            identityId: 'id-1',
            provider: 'google',
            createdAt: '2026-12-11T00:00:00Z',
            updatedAt: '2026-12-11T00:00:00Z',
            lastSignInAt: '2026-12-11T00:00:00Z',
          ),
        ],
      );
      expect(repo.isGoogleOnlyAccount(googleOnly), isTrue);
      expect(repo.hasGoogleIdentity(googleOnly), isTrue);
      expect(repo.hasEmailPasswordIdentity(googleOnly), isFalse);

      final dualProvider = _buildUser(
        id: 'u-dual',
        email: 'd@example.com',
        identities: [
          const UserIdentity(
            id: 'sub-123',
            userId: 'u-dual',
            identityData: {'sub': 'sub-123'},
            identityId: 'id-1',
            provider: 'google',
            createdAt: '2026-12-11T00:00:00Z',
            updatedAt: '2026-12-11T00:00:00Z',
            lastSignInAt: '2026-12-11T00:00:00Z',
          ),
          const UserIdentity(
            id: 'd@example.com',
            userId: 'u-dual',
            identityData: {'email': 'd@example.com'},
            identityId: 'id-2',
            provider: 'email',
            createdAt: '2026-12-11T00:00:00Z',
            updatedAt: '2026-12-11T00:00:00Z',
            lastSignInAt: '2026-12-11T00:00:00Z',
          ),
        ],
      );
      expect(repo.isGoogleOnlyAccount(dualProvider), isFalse);
      expect(repo.hasEmailPasswordIdentity(dualProvider), isTrue);
    });

    test('T-E1-5: Listener mendeteksi E2EE_IDENTITY_RESET tepat 1x per marker & meredam pemicu sesi lokal', () async {
      PasswordChangeAlertListener.clearLocalSecurityEventsForTest();
      var pwCount = 0;
      final e2eeMarkers = <String>[];

      final listener = PasswordChangeAlertListener.forTest(
        triggerSecurityAlertOverride: () async => pwCount++,
        triggerE2eeResetAlertOverride: (marker) async => e2eeMarkers.add(marker),
      );

      // 1. Penanda lokal didaftarkan oleh sesi pembuat -> tidak memicu alert diri sendiri
      const localMarker = 'E2EE_IDENTITY_RESET:local-uuid-1';
      PasswordChangeAlertListener.registerLocalSecurityEvent(localMarker);
      await listener.processProfileUpdate(
        oldRecord: {'last_security_event': null},
        newRecord: {'last_security_event': localMarker},
      );
      expect(e2eeMarkers, isEmpty);

      // 2. Penanda dari sesi lain -> memicu tepat 1x walau ada update profil lanjutan
      const remoteMarker = 'E2EE_IDENTITY_RESET:remote-uuid-2';
      await listener.processProfileUpdate(
        oldRecord: {'last_security_event': localMarker},
        newRecord: {'last_security_event': remoteMarker},
      );
      await listener.processProfileUpdate(
        oldRecord: {'id': 'u1'},
        newRecord: {'last_security_event': remoteMarker, 'bio': 'update'},
      );
      expect(e2eeMarkers, equals([remoteMarker]));

      // 3. PASSWORD_CHANGED tetap terklasifikasi terpisah tanpa tertukar
      await listener.processProfileUpdate(
        oldRecord: {'last_security_event': remoteMarker},
        newRecord: {'last_security_event': 'PASSWORD_CHANGED:pw-1'},
      );
      expect(pwCount, equals(1));
      expect(e2eeMarkers.length, equals(1));

      listener.dispose();
      PasswordChangeAlertListener.clearLocalSecurityEventsForTest();
    });

    test('B-12 (Keputusan 4B): Migrasi 150 & EF delete-account memakai rate-limit DB persisten, subjek tanpa IP, dan hop IP tepercaya', () {
      final sql150 = File(
        'supabase/migrations/150_harden_suspended_delete_rate_limit.sql',
      ).readAsStringSync();
      expect(sql150, contains('CREATE TABLE IF NOT EXISTS public.suspended_delete_attempts'));
      expect(sql150, contains('REVOKE ALL ON TABLE public.suspended_delete_attempts FROM PUBLIC, anon, authenticated'));
      expect(sql150, contains('CREATE OR REPLACE FUNCTION public.check_and_record_suspended_delete_attempt('));
      expect(sql150, contains('pg_advisory_xact_lock'));
      expect(sql150, contains('REVOKE ALL ON FUNCTION public.check_and_record_suspended_delete_attempt('));
      expect(sql150, contains('CREATE OR REPLACE FUNCTION public.verify_suspended_user_password('));
      expect(sql150, contains('PERFORM crypt('));
      expect(sql150, isNot(contains('current_user')));

      final ts = File('supabase/functions/delete-account/index.ts').readAsStringSync();
      for (final line in ts.split('\n')) {
        expect(
          line.trimLeft().startsWith('#'),
          isFalse,
          reason: 'Komentar # tidak boleh dipakai di Deno TS: $line',
        );
      }
      expect(ts, isNot(contains('new Map')));
      expect(ts, isNot(contains('subj:\${clientIp}:')));
      expect(ts, contains('check_and_record_suspended_delete_attempt'));
      expect(ts, contains('`id:\${rateSubject}`'));
      expect(ts, contains('`google:\${claimSub}`'));
      expect(ts, contains('hops[hops.length - 1]'));
      // T-6: cf-connecting-ip dihapus total; IP diambil hanya dari hop paling kanan x-forwarded-for.
      final fnStart = ts.indexOf('function getClientIp');
      final fnEnd = ts.indexOf('function checkPersistentRateLimit');
      final fnBody = ts.substring(fnStart, fnEnd);
      expect(fnBody, isNot(contains('cf-connecting-ip')));
      expect(fnBody, contains('hops[hops.length - 1]'));
    });

    test(
      'B-13 (Keputusan 3A): Migrasi 151 & Probe E1 memperluas purge laporan 12 bulan ke anonim parsial',
      () {
        final sql151 = File(
          'supabase/migrations/151_purge_partial_anonymized_reports.sql',
        ).readAsStringSync();
        expect(
          sql151,
          contains(
            'CREATE OR REPLACE FUNCTION public.purge_anonymized_user_reports()',
          ),
        );
        expect(
          sql151,
          contains('reporter_id IS NULL OR reported_user_id IS NULL'),
        );
        expect(sql151, contains("INTERVAL '12 months'"));
        expect(
          sql151,
          contains(
            'REVOKE ALL ON FUNCTION public.purge_anonymized_user_reports() FROM PUBLIC, anon, authenticated;',
          ),
        );
        expect(
          sql151,
          contains(
            'GRANT EXECUTE ON FUNCTION public.purge_anonymized_user_reports() TO service_role;',
          ),
        );
        expect(sql151.contains('current_user'), isFalse);

        final probeSql = File(
          'supabase/probes/probe_eksekusi_gelombang5_e1_2026-12-11.sql',
        ).readAsStringSync();
        expect(probeSql, contains('anonim parsial >12 bulan terhapus'));
        expect(probeSql, contains('belum teranonimkan >12 bulan selamat'));
      },
    );

    test(
      'B-1 & B-9: Migrasi 152, Probe Bagian B, & EF delete-account menerapkan kunci deterministik hold, scrub reaksi global, decode media, & pelaporan terstruktur',
      () {
        final sql152 = File(
          'supabase/migrations/152_harden_legal_hold_locks_reactions_and_media_paths.sql',
        ).readAsStringSync();
        expect(
          sql152,
          contains('CREATE OR REPLACE FUNCTION public.decode_uri_component_once'),
        );
        expect(
          sql152,
          contains('CREATE OR REPLACE FUNCTION public.admin_set_legal_hold('),
        );
        expect(
          sql152,
          contains('CREATE OR REPLACE FUNCTION public.delete_account_atomic('),
        );
        expect(
          sql152,
          contains('CREATE OR REPLACE FUNCTION public.filter_unheld_chat_media_paths('),
        );
        expect(sql152, contains('ORDER BY id ASC'));
        expect(sql152, contains('ORDER BY p_lock.id ASC'));
        expect(sql152, contains('FOR UPDATE'));
        // Reaksi tidak mensyaratkan room_participants lagi pada WHERE scrub reaksi
        expect(
          sql152,
          isNot(
            contains(
              'WHERE rp.room_id = m.room_id\n        AND rp.profile_id = p_user_id',
            ),
          ),
        );
        expect(
          sql152,
          contains(
            'REVOKE ALL ON FUNCTION public.filter_unheld_chat_media_paths(TEXT[]) FROM PUBLIC, anon, authenticated;',
          ),
        );
        expect(
          sql152,
          contains(
            'GRANT EXECUTE ON FUNCTION public.filter_unheld_chat_media_paths(TEXT[]) TO service_role;',
          ),
        );
        expect(sql152.contains('current_user'), isFalse);

        final ts = File(
          'supabase/functions/delete-account/index.ts',
        ).readAsStringSync();
        for (final line in ts.split('\n')) {
          expect(line.trimLeft().startsWith('#'), isFalse);
        }
        expect(ts, contains('filter_unheld_chat_media_paths'));
        expect(ts, contains('p_already_decoded: true'));
        expect(ts, isNot(contains('decodeURIComponent')));
        expect(ts, contains('media_cleanup'));
        expect(ts, contains('skipped_legal_hold'));
        expect(ts, contains('failed_batches'));
        expect(ts, contains('failed_paths'));

        final probeB = File(
          'supabase/probes/probe_bagian_b_server_2026-12-12.sql',
        ).readAsStringSync();
        expect(probeB, contains('BEGIN;'));
        expect(probeB, contains('ROLLBACK;'));
        expect(probeB, contains('reaksi pada pesan ber-legal-hold dipertahankan utuh'));
        expect(probeB, contains('filter_unheld_chat_media_paths'));
      },
    );

    test(
      'T-1 (B-4): Jalur Google sub-first (Migrasi 153 + EF delete-account) mendukung email NULL & tetap tolak cabang sandi tanpa email',
      () {
        final sql153 = File(
          'supabase/migrations/153_resolve_suspended_user_by_google_sub.sql',
        ).readAsStringSync();
        expect(
          sql153,
          contains('CREATE OR REPLACE FUNCTION public.resolve_suspended_user_by_google_sub('),
        );
        expect(sql153, contains('SET search_path = public, auth, pg_temp'));
        expect(sql153, contains("WHERE i.provider = 'google'"));
        expect(
          sql153,
          contains(
            'REVOKE ALL ON FUNCTION public.resolve_suspended_user_by_google_sub(TEXT) FROM PUBLIC, anon, authenticated;',
          ),
        );
        expect(
          sql153,
          contains(
            'GRANT EXECUTE ON FUNCTION public.resolve_suspended_user_by_google_sub(TEXT) TO service_role;',
          ),
        );
        expect(sql153.contains('current_user'), isFalse);

        final ts = File('supabase/functions/delete-account/index.ts').readAsStringSync();
        // Kontra-contoh cbc2067: gerbang getUser tidak lagi menolak `!userData.user.email`
        expect(
          ts,
          isNot(contains('if (userErr || !userData?.user || !userData.user.email)')),
        );
        // Cabang password tetap menolak email kosong
        expect(
          RegExp(r'if \(password\)\s*\{\s*if \(!targetUser\.email').hasMatch(ts),
          isTrue,
        );
        // Cabang Google memakai evaluateGoogleClaimsForAccount + sub-first RPC
        expect(ts, contains('evaluateGoogleClaimsForAccount'));
        expect(ts, contains('resolve_suspended_user_by_google_sub'));
        expect(ts, contains('hasGoogleIdentityWithoutSub'));
        expect(ts, contains('`google:\${claimSub}`'));
        // Fallback email hanya saat sub lookup tidak menemukan user
        expect(
          ts.indexOf('resolve_suspended_user_by_google_sub'),
          lessThan(ts.indexOf('resolve_suspended_user_by_email')),
        );
      },
    );

    test(
      'T-2 (B-8): Migrasi 154 memperketat penjaga cron postgres pada purge_anonymized_user_reports + assert keras cron.job',
      () {
        final sql154 = File(
          'supabase/migrations/154_harden_purge_reports_cron_guard_and_assert.sql',
        ).readAsStringSync();
        expect(
          sql154,
          contains(
            'CREATE OR REPLACE FUNCTION public.purge_anonymized_user_reports()',
          ),
        );
        expect(
          sql154,
          contains('session_user IN (\'postgres\', \'supabase_admin\')'),
        );
        expect(
          sql154,
          contains('reporter_id IS NULL OR reported_user_id IS NULL'),
        );
        expect(
          sql154,
          contains('purge_anonymized_user_reports_job'),
        );
        expect(sql154, contains("'30 3 * * *'"));
        expect(sql154, contains("'SELECT public.purge_anonymized_user_reports();'"));
        expect(sql154, contains("COALESCE(v_job.username, '') NOT IN ('postgres', 'supabase_admin')"));
        expect(sql154, contains('T-2 ASSERT GAGAL'));
        expect(
          sql154,
          contains(
            'REVOKE ALL ON FUNCTION public.purge_anonymized_user_reports() FROM PUBLIC, anon, authenticated;',
          ),
        );
        expect(
          sql154,
          contains(
            'GRANT EXECUTE ON FUNCTION public.purge_anonymized_user_reports() TO service_role;',
          ),
        );
        expect(sql154.contains('current_user'), isFalse);
      },
    );

    test(
      'T-5 (B-9): Migrasi 155 men-decode jalur chat-media tepat satu kali (a%2520b -> a%20b) & tanpa decode ulang di EF',
      () {
        final sql155 = File(
          'supabase/migrations/155_fix_single_pass_media_path_decode.sql',
        ).readAsStringSync();
        expect(
          sql155,
          contains('CREATE OR REPLACE FUNCTION public.delete_account_atomic(p_user_id UUID)'),
        );
        expect(
          sql155,
          contains('DROP FUNCTION IF EXISTS public.filter_unheld_chat_media_paths(TEXT[]);'),
        );
        expect(
          sql155,
          contains(
            'CREATE OR REPLACE FUNCTION public.filter_unheld_chat_media_paths(\n  p_paths TEXT[],\n  p_already_decoded BOOLEAN DEFAULT false\n)',
          ),
        );
        expect(
          sql155,
          contains(
            'REVOKE ALL ON FUNCTION public.filter_unheld_chat_media_paths(TEXT[], BOOLEAN) FROM PUBLIC, anon, authenticated;',
          ),
        );
        expect(
          sql155,
          contains(
            'GRANT EXECUTE ON FUNCTION public.filter_unheld_chat_media_paths(TEXT[], BOOLEAN) TO service_role;',
          ),
        );
        expect(sql155.contains('current_user'), isFalse);
      },
    );

    test(
      'T-6 (B-12): Migrasi 156 menyelaraskan dummy bcrypt cost 10 & EF delete-account menghapus cf-connecting-ip',
      () {
        final sql156 = File(
          'supabase/migrations/156_align_suspended_dummy_bcrypt_cost.sql',
        ).readAsStringSync();
        expect(sql156, contains(r'$2a$10$'));
        expect(sql156, isNot(contains(r'$2a$06$')));
        expect(
          sql156,
          contains('CREATE OR REPLACE FUNCTION public.verify_suspended_user_password('),
        );
        expect(
          sql156,
          contains(
            'REVOKE ALL ON FUNCTION public.verify_suspended_user_password(TEXT, TEXT) FROM PUBLIC, anon, authenticated;',
          ),
        );
        expect(
          sql156,
          contains(
            'GRANT EXECUTE ON FUNCTION public.verify_suspended_user_password(TEXT, TEXT) TO service_role;',
          ),
        );
        expect(sql156.contains('current_user'), isFalse);

        final ts = File(
          'supabase/functions/delete-account/index.ts',
        ).readAsStringSync();
        expect(ts, isNot(contains('cf-connecting-ip')));
      },
    );

    test(
      'T-9: Kedua probe repo diselaraskan ke versi kanonis + cek Bagian 0 T-2 & double-encode T-5',
      () {
        final probeE1 = File(
          'supabase/probes/probe_eksekusi_gelombang5_e1_2026-12-11.sql',
        ).readAsStringSync();
        expect(probeE1, contains('pin_hash'));
        expect(probeE1, contains("'normal'"));
        expect(probeE1, isNot(contains("'direct'")));
        expect(probeE1, contains('ON CONFLICT'));
        expect(probeE1, contains("session_user IN (%postgres%"));
        expect(probeE1, contains('resolve_suspended_user_by_google_sub(text)'));
        expect(probeE1, contains('v_purge_fixture_ok'));
        expect(probeE1, contains("COALESCE(v_cron_username, '') NOT IN ('postgres', 'supabase_admin')"));
        expect(probeE1, contains("NOT has_function_privilege('service_role'"));

        final probeB = File(
          'supabase/probes/probe_bagian_b_server_2026-12-12.sql',
        ).readAsStringSync();
        expect(probeB, contains('pin_hash'));
        expect(probeB, contains('ON CONFLICT'));
        expect(probeB, contains('blobs/a%2520b.bin'));
        expect(probeB, contains('blobs/a%20b.bin'));
        expect(probeB, contains('filter_unheld_chat_media_paths(text[],boolean)'));
        expect(probeB, contains('v_deleted_ok'));
        expect(probeB, contains("v_rx IS DISTINCT FROM '{}'::jsonb"));
        expect(probeB, contains('NOT v_svc_ok'));
      },
    );
  });
}
