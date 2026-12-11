import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final sql = File(
    'supabase/migrations/147_harden_legal_hold_and_admin_rpcs.sql',
  ).readAsStringSync();

  group('Gelombang 5 Paket P1 — Kontrak SQL Migration 147', () {
    test('Tanpa current_user pada SECURITY DEFINER dan berada di dalam transaksi BEGIN..COMMIT', () {
      expect(sql, contains('BEGIN;'));
      expect(sql, contains('COMMIT;'));
      final codeOnly = sql
          .split('\n')
          .where((line) => !line.trimLeft().startsWith('--'))
          .join('\n');
      expect(codeOnly, isNot(contains('current_user')));
    });

    test('T-P1-1: Trigger legal hold messages BEFORE UPDATE OR DELETE + 14 kolom bukti + reactions lolos', () {
      expect(sql, contains('BEFORE UPDATE OR DELETE ON public.messages'));
      expect(sql, contains("IF TG_OP = 'DELETE' THEN"));
      expect(sql, contains("RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;"));

      for (final col in [
        'content',
        'media_url',
        'is_deleted',
        'deleted_at',
        'is_silent_deleted',
        'auto_delete_at',
        'sender_id',
        'room_id',
        'created_at',
        'msg_type',
        'is_view_once',
        'reply_to_id',
        'is_encrypted',
        'edited_at',
      ]) {
        expect(sql, contains('NEW.$col IS DISTINCT FROM OLD.$col'));
      }
      expect(sql, isNot(contains('NEW.reactions IS DISTINCT FROM OLD.reactions')));
    });

    test('T-P1-2: Helper SECURITY DEFINER can_delete_chat_media melindungi pemilik keluar room', () {
      expect(
        sql,
        contains('CREATE OR REPLACE FUNCTION public.can_delete_chat_media('),
      );
      expect(sql, contains('SECURITY DEFINER'));
      expect(sql, contains('SET search_path = public, storage, pg_temp'));
      expect(sql, contains('IF p_owner IS DISTINCT FROM v_uid THEN'));
      expect(
        sql,
        contains('AND public.can_delete_chat_media(name, owner)'),
      );
    });

    test('T-P1-3: legal_hold_case_ref diisolasi ke tabel privat public.legal_hold_cases', () {
      expect(sql, contains('CREATE TABLE IF NOT EXISTS public.legal_hold_cases'));
      expect(
        sql,
        contains('ALTER TABLE public.legal_hold_cases ENABLE ROW LEVEL SECURITY;'),
      );
      expect(
        sql,
        contains('REVOKE ALL ON TABLE public.legal_hold_cases FROM PUBLIC, anon, authenticated;'),
      );
      expect(sql, contains('LEFT JOIN public.legal_hold_cases lhc ON lhc.user_id = p.id'));
      expect(sql, contains("'legal_hold_case_ref', lhc.case_ref"));
    });

    test('T-P1-4 & T-P2-10d: Cabut EXECUTE oracle is_active_admin & fungsi trigger email', () {
      expect(
        sql,
        contains(
          'REVOKE ALL ON FUNCTION public.is_active_admin(UUID) FROM PUBLIC, anon, authenticated;',
        ),
      );
      expect(
        sql,
        contains(
          'GRANT EXECUTE ON FUNCTION public.is_active_admin(UUID) TO service_role;',
        ),
      );
      expect(
        sql,
        contains(
          'REVOKE ALL ON FUNCTION public.sync_profile_email_on_auth_update() FROM PUBLIC, anon, authenticated;',
        ),
      );
    });

    test('T-P1-5: Penolakan target hantu (NOT_FOUND) dijalankan sebelum INSERT audit', () {
      for (final fnName in [
        'admin_set_legal_hold',
        'admin_suspend_user',
        'admin_unsuspend_user',
        'admin_set_admin',
      ]) {
        final fnStart = sql.indexOf('CREATE OR REPLACE FUNCTION public.$fnName');
        expect(fnStart, greaterThan(-1), reason: '$fnName wajib ada di migrasi 147');
        final notFoundIdx = sql.indexOf('NOT_FOUND', fnStart);
        final auditInsertIdx = sql.indexOf('INSERT INTO public.admin_audit_logs', fnStart);
        expect(notFoundIdx, greaterThan(fnStart), reason: '$fnName wajib cek NOT_FOUND');
        expect(
          notFoundIdx,
          lessThan(auditInsertIdx),
          reason: '$fnName wajib tolak target hantu sebelum menulis audit',
        );
      }

      // Pastikan seluruh penjaga lama 145 pada admin_suspend_user tetap utuh
      expect(sql, contains('DELETE FROM auth.sessions WHERE user_id = p_target_user_id'));
      expect(sql, contains('SUSPEND_BLOCKED'));
    });

    test('T-P1-6: admin_set_admin teraudit + LAST_ADMIN_BLOCKED + guard trigger + integrasi admin_portal', () {
      expect(sql, contains("'SET_ADMIN'"));
      expect(sql, contains("'REVOKE_ADMIN'"));
      expect(sql, contains("current_setting('mekaar.allow_admin_role_change', true) <> 'true'"));
      expect(sql, contains('LAST_ADMIN_BLOCKED'));

      final routeSrc = File(
        'admin_portal/app/api/admin/set-admin/route.ts',
      ).readAsStringSync();
      expect(routeSrc, contains('is_suspended'));
      expect(routeSrc, contains('admin_set_admin'));
      expect(routeSrc, contains('p_ip_address'));
      expect(routeSrc, contains('LAST_ADMIN_BLOCKED'));

      final usersSrc = File(
        'admin_portal/app/dashboard/users/page.tsx',
      ).readAsStringSync();
      expect(usersSrc, contains('/api/admin/set-admin'));
      expect(usersSrc, contains('Cabut Admin'));
      expect(usersSrc, contains('Jadikan Admin'));

      final auditSrc = File(
        'admin_portal/app/dashboard/audit-logs/page.tsx',
      ).readAsStringSync();
      expect(auditSrc, contains('SET_ADMIN'));
      expect(auditSrc, contains('REVOKE_ADMIN'));

      final tableSrc = File(
        'admin_portal/components/audit-log-table.tsx',
      ).readAsStringSync();
      expect(tableSrc, contains('SET_ADMIN'));
      expect(tableSrc, contains('REVOKE_ADMIN'));
    });
  });

  group('Gelombang 5 Paket P1 — Kontrak SQL Migration 148 (Fix NULL GUC Guard)', () {
    final sql148 = File(
      'supabase/migrations/148_fix_admin_role_change_guc_null_guard.sql',
    ).readAsStringSync();

    test('Berada dalam BEGIN..COMMIT dan bebas current_user pada SECURITY DEFINER', () {
      expect(sql148, contains('BEGIN;'));
      expect(sql148, contains('COMMIT;'));
      final codeOnly = sql148
          .split('\n')
          .where((line) => !line.trimLeft().startsWith('--'))
          .join('\n');
      expect(codeOnly, isNot(contains('current_user')));
    });

    test('Menggunakan COALESCE NULL-safe untuk GUC dan mempertahankan seluruh guard trigger', () {
      expect(
        sql148,
        contains('CREATE OR REPLACE FUNCTION public.guard_profiles_privileged_columns()'),
      );
      expect(
        sql148,
        contains("COALESCE(current_setting('mekaar.allow_admin_role_change', true), '') <> 'true'"),
      );
      expect(sql148, contains('NEW.is_admin := false;'));
      expect(
        sql148,
        contains('NEW.legal_hold_active IS DISTINCT FROM OLD.legal_hold_active'),
      );
      expect(
        sql148,
        contains(
          'REVOKE ALL ON FUNCTION public.guard_profiles_privileged_columns() FROM PUBLIC, anon, authenticated;',
        ),
      );
    });
  });
}
