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
  });
}
