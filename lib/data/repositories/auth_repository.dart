import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'dart:math' as math;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/storage/mekaar_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../models/user_model.dart';
import '../services/database_key_service.dart';
import '../services/e2ee_service.dart';
import '../services/group_e2ee_service.dart';
import '../services/group_key_distribution_service.dart';
import '../services/local_message_database.dart';
import '../services/local_storage_usage_service.dart';
import '../services/local_vault_database.dart';
import '../services/supabase_service.dart';
import '../services/turn_credentials_service.dart';
import 'device_repository.dart';

enum SuspendedPinGateDecision {
  requireMasterPin,
  blockMissingLocalPin,
  allowPasswordOrGoogleOnly,
  blockVerificationError,
}

class AuthRepository {
  final SupabaseService _supabaseService;
  final FlutterSecureStorage _secureStorage = MekaarSecureStorage.instance;

  AuthRepository(this._supabaseService);

  static const String _googleWebClientId =
      '5478970655-cc7ai5bm7370leogup4pkv32rkrs1lae.apps.googleusercontent.com';

  Future<User?> signInWithGoogle() async {
    final googleSignIn = GoogleSignIn(serverClientId: _googleWebClientId);

    final googleUser = await googleSignIn.signIn();
    if (googleUser == null) return null; // Dibatalkan oleh pengguna

    final googleAuth = await googleUser.authentication;
    final idToken = googleAuth.idToken;
    final accessToken = googleAuth.accessToken;

    if (idToken == null || idToken.isEmpty) {
      throw Exception(
        'Gagal memperoleh ID Token dari Google. Pastikan Google Auth terkonfigurasi dengan benar.',
      );
    }

    final response = await _supabaseService.client.auth.signInWithIdToken(
      provider: OAuthProvider.google,
      idToken: idToken,
      accessToken: accessToken,
    );

    if (response.user != null) {
      await clearStaleLocalStateIfUserChanged(response.user!.id);
    }

    return response.user;
  }

  /// Memaksa pengambilan ID Token Google segar tanpa menukar sesi Supabase aktif
  /// untuk re-autentikasi penghapusan akun (T-E1-4).
  Future<String?> reauthenticateWithGoogle() async {
    final googleSignIn = GoogleSignIn(serverClientId: _googleWebClientId);
    try {
      await googleSignIn.signOut();
    } catch (_) {}

    final googleUser = await googleSignIn.signIn();
    if (googleUser == null) return null;

    final googleAuth = await googleUser.authentication;
    final idToken = googleAuth.idToken;
    if (idToken == null || idToken.isEmpty) {
      throw Exception(
        'Gagal memperoleh ID Token Google segar untuk verifikasi ulang.',
      );
    }
    return idToken;
  }

  /// Memeriksa apakah [user] memiliki identitas email/kata sandi (berdasarkan
  /// daftar `identities` terlebih dahulu, dengan fallback `appMetadata`).
  bool hasEmailPasswordIdentity([User? user]) {
    final target = user ?? _supabaseService.currentUser;
    if (target == null) return false;
    final identities = target.identities;
    if (identities != null && identities.isNotEmpty) {
      return identities.any((i) => i.provider.toLowerCase() == 'email');
    }
    final providers = target.appMetadata['providers'];
    if (providers is List && providers.isNotEmpty) {
      return providers.any((p) => p?.toString().toLowerCase() == 'email');
    }
    final single = target.appMetadata['provider']?.toString().toLowerCase();
    return single == null || single.isEmpty || single == 'email';
  }

  /// Memeriksa apakah [user] memiliki identitas Google tertaut.
  bool hasGoogleIdentity([User? user]) {
    final target = user ?? _supabaseService.currentUser;
    if (target == null) return false;
    final identities = target.identities;
    if (identities != null && identities.isNotEmpty) {
      return identities.any((i) => i.provider.toLowerCase() == 'google');
    }
    final providers = target.appMetadata['providers'];
    if (providers is List && providers.isNotEmpty) {
      return providers.any((p) => p?.toString().toLowerCase() == 'google');
    }
    final single = target.appMetadata['provider']?.toString().toLowerCase();
    return single == 'google';
  }

  /// Bernilai `true` hanya untuk akun Google-only (memiliki Google, tanpa kata sandi email).
  bool isGoogleOnlyAccount([User? user]) {
    final target = user ?? _supabaseService.currentUser;
    if (target == null) return false;
    return hasGoogleIdentity(target) && !hasEmailPasswordIdentity(target);
  }

  Future<bool> isUsernameAvailable(String username) async {
    try {
      // 1. Coba RPC aman is_username_available (Remediasi H2)
      try {
        final rpcRes = await _supabaseService.client.rpc(
          'is_username_available',
          params: {'p_username': username.trim()},
        );
        if (rpcRes is bool) return rpcRes;
      } catch (_) {}

      // 2. Fallback query langsung jika RPC belum termigrasi di database lokal
      final res = await _supabaseService.client
          .from('public_profiles')
          .select('id')
          .eq('username', username)
          .maybeSingle();
      return res == null;
    } catch (_) {
      return false;
    }
  }

  Future<String?> uploadAndUpdateAvatar(File imageFile) async {
    try {
      final user = _supabaseService.client.auth.currentUser;
      if (user == null) throw Exception('User not logged in');

      final rawExt = imageFile.path.split('.').last.toLowerCase();
      final ext =
          (rawExt == 'jpeg' ||
              rawExt == 'jpg' ||
              rawExt == 'png' ||
              rawExt == 'webp')
          ? rawExt
          : 'jpg';
      final fileName = 'avatar.$ext';
      final storagePath = '${user.id}/$fileName';

      // Upload to Supabase Storage bucket 'avatars'
      await _supabaseService.client.storage
          .from('avatars')
          .upload(
            storagePath,
            imageFile,
            fileOptions: const FileOptions(cacheControl: '3600', upsert: true),
          );

      // Get public URL
      final publicUrl = _supabaseService.client.storage
          .from('avatars')
          .getPublicUrl(storagePath);

      // Add timestamp to avoid caching issues on client side
      final timestampUrl =
          '$publicUrl?t=${DateTime.now().millisecondsSinceEpoch}';

      // Update profile
      await _supabaseService.client
          .from('profiles')
          .update({'avatar_url': timestampUrl})
          .eq('id', user.id);

      return timestampUrl;
    } catch (e) {
      debugPrint('Error uploading avatar: $e');
      rethrow;
    }
  }

  Future<void> deleteAvatar() async {
    try {
      final user = _supabaseService.client.auth.currentUser;
      if (user == null) throw Exception('User not logged in');

      // 1. Update profiles table: set avatar_url = null
      await _supabaseService.client
          .from('profiles')
          .update({
            'avatar_url': null,
            'updated_at': DateTime.now().toIso8601String(),
          })
          .eq('id', user.id);

      // 2. Best-effort cleanup files in Supabase storage bucket 'avatars'
      try {
        final files = await _supabaseService.client.storage
            .from('avatars')
            .list(path: user.id);
        if (files.isNotEmpty) {
          final paths = files.map((f) => '${user.id}/${f.name}').toList();
          await _supabaseService.client.storage.from('avatars').remove(paths);
        }
      } catch (e) {
        debugPrint('Best-effort avatar storage cleanup: $e');
      }
    } catch (e) {
      debugPrint('Error deleting avatar: $e');
      rethrow;
    }
  }

  // Sign in with email and password (termasuk blokir akun tersuspensi setara login username, AP-04/PM-03)
  Future<User?> signInWithEmail(String email, String password) async {
    final response = await _supabaseService.client.auth.signInWithPassword(
      email: email,
      password: password,
    );
    final user = response.user;
    if (user != null) {
      final statusRow = await _supabaseService.client
          .from('profiles')
          .select('is_suspended, suspension_reason')
          .eq('id', user.id)
          .maybeSingle();
      if (statusRow != null && statusRow['is_suspended'] == true) {
        final reason =
            (statusRow['suspension_reason'] as String?)?.trim() ?? '';
        await _supabaseService.client.auth.signOut();
        throw Exception(
          reason.isNotEmpty
              ? 'Akun ditangguhkan: $reason'
              : 'Akun ditangguhkan oleh administrator.',
        );
      }
      await clearStaleLocalStateIfUserChanged(user.id);
    }
    return user;
  }

  /// Meminta pengiriman tautan/OTP pemulihan password melalui Edge Function tanpa oracle email (PM-01).
  Future<void> sendPasswordResetEmail(String input) async {
    final clean = input.trim();
    if (clean.isEmpty) {
      throw Exception('Email atau username wajib diisi.');
    }

    final response = await _supabaseService.client.functions.invoke(
      'request-password-reset',
      body: {'action': 'request', 'identifier': clean},
    );
    if (response.status >= 400) {
      final errMsg = response.data is Map
          ? (response.data['error'] as String? ??
                'Gagal memproses permintaan pemulihan.')
          : 'Gagal memproses permintaan pemulihan.';
      throw Exception(errMsg);
    }
  }

  /// Verifikasi OTP recovery dan perbarui kata sandi sepenuhnya di server
  /// melalui Edge Function tanpa mengekspos email maupun token ke klien (PM-01/PM-02).
  Future<void> resetPasswordWithOtp({
    required String identifier,
    required String token,
    required String newPassword,
  }) async {
    final cleanIdentifier = identifier.trim();
    final cleanToken = token.trim();
    final cleanPassword = newPassword.trim();
    if (cleanIdentifier.isEmpty) {
      throw Exception('Email atau username wajib diisi.');
    }
    if (cleanToken.length != 6) {
      throw Exception('Masukkan 6 digit kode OTP yang valid.');
    }
    if (cleanPassword.length < 6) {
      throw Exception('Password minimal 6 karakter.');
    }

    final response = await _supabaseService.client.functions.invoke(
      'request-password-reset',
      body: {
        'action': 'verify',
        'identifier': cleanIdentifier,
        'token': cleanToken,
        'newPassword': cleanPassword,
      },
    );
    if (response.status >= 400) {
      final errMsg = response.data is Map
          ? (response.data['error'] as String? ??
                'Kode OTP tidak valid atau sudah kedaluwarsa.')
          : 'Kode OTP tidak valid atau sudah kedaluwarsa.';
      throw Exception(errMsg);
    }
    await save2faVerified(false);
  }

  // Sign up with email, password, and username
  Future<User?> signUpWithEmail(
    String email,
    String password,
    String username,
  ) async {
    final response = await _supabaseService.client.auth.signUp(
      email: email,
      password: password,
      data: {'username': username},
    );
    final user = response.user;

    // Fallback upsert to profiles in case trigger didn't persist username
    if (user != null) {
      try {
        await _supabaseService.client.from('profiles').upsert({
          'id': user.id,
          'username': username,
          'email': email,
          'pin_hash': '',
          'updated_at': DateTime.now().toIso8601String(),
        }, onConflict: 'id');
      } catch (_) {
        // Trigger already handled it or RLS blocks; not fatal for register flow.
      }
      await clearStaleLocalStateIfUserChanged(user.id);
    }

    return user;
  }

  // Sign in with username or email
  Future<User?> signInWithUsernameOrEmail(String input, String password) async {
    final clean = input.trim();
    if (clean.isEmpty) throw Exception('Username atau email wajib diisi');

    // 1. Jika pengguna memasukkan email secara langsung
    if (clean.contains('@')) {
      return signInWithEmail(clean, password);
    }

    // 2. Jika memasukkan username: Autentikasi via Edge Function login-with-username (Remediasi H3)
    // Menghilangkan kebocoran alamat email pengguna ke publik
    try {
      final response = await _supabaseService.client.functions.invoke(
        'login-with-username',
        body: {'username': clean, 'password': password},
      );

      if (response.status == 200 && response.data != null) {
        final data = response.data as Map<String, dynamic>;
        final sessionMap = data['session'] as Map<String, dynamic>?;
        if (sessionMap != null) {
          final refreshToken = sessionMap['refresh_token'] as String?;
          if (refreshToken != null && refreshToken.isNotEmpty) {
            final authResponse = await _supabaseService.client.auth.setSession(
              refreshToken,
            );
            final signedInUser = authResponse.user;
            if (signedInUser != null) {
              await clearStaleLocalStateIfUserChanged(signedInUser.id);
            }
            return signedInUser;
          }
        }
      }

      final errorMsg = response.data is Map
          ? (response.data['error'] as String? ??
                'Username atau kata sandi tidak valid')
          : 'Username atau kata sandi tidak valid';
      throw Exception(errorMsg);
    } catch (e) {
      final errStr = e.toString();
      if (errStr.contains('Akun ditangguhkan')) {
        rethrow;
      }

      // Jika exception awal adalah FunctionException dengan payload error
      if (e is FunctionException && e.details is Map) {
        final detailsMap = e.details as Map;
        final serverError = detailsMap['error'] as String?;
        if (serverError != null && serverError.isNotEmpty) {
          throw Exception(serverError);
        }
      }
      rethrow;
    }
  }

  // Update username in profiles table (dengan validasi cooldown via RPC / timestamp)
  Future<Profile> updateUsername(String username) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final clean = username.trim().toLowerCase();

    // 1. Coba panggil RPC change_username yang memvalidasi format, keunikan, dan cooldown 60 hari
    try {
      await _supabaseService.client.rpc(
        'change_username',
        params: {'p_new_username': clean},
      );
      final refreshed = await getProfile();
      if (refreshed != null) return refreshed;
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('tunggu') ||
          msg.contains('digunakan') ||
          msg.contains('karakter') ||
          msg.contains('huruf kecil')) {
        rethrow;
      }
      // Fallback update langsung jika RPC belum tersedia di server
      final response = await _supabaseService.client
          .from('profiles')
          .update({
            'username': clean,
            'username_last_changed_at': DateTime.now()
                .toUtc()
                .toIso8601String(),
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', userId)
          .select()
          .single();
      return Profile.fromJson(response);
    }

    final p = await getProfile();
    if (p == null) throw Exception('Profil tidak ditemukan');
    return p;
  }

  // Update display name in profiles table
  Future<Profile> updateDisplayName(String displayName) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final response = await _supabaseService.client
        .from('profiles')
        .update({
          'display_name': displayName,
          'updated_at': DateTime.now().toIso8601String(),
        })
        .eq('id', userId)
        .select()
        .single();
    return Profile.fromJson(response);
  }

  // Update bio in profiles table
  Future<Profile> updateBio(String bio) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final response = await _supabaseService.client
        .from('profiles')
        .update({'bio': bio, 'updated_at': DateTime.now().toIso8601String()})
        .eq('id', userId)
        .select()
        .single();
    return Profile.fromJson(response);
  }

  // Update last_seen_privacy preference
  Future<Profile> updateLastSeenPrivacy(String privacyValue) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final response = await _supabaseService.client
        .from('profiles')
        .update({
          'last_seen_privacy': privacyValue,
          'updated_at': DateTime.now().toIso8601String(),
        })
        .eq('id', userId)
        .select()
        .single();
    return Profile.fromJson(response);
  }

  // Perbarui preferensi privasi foto profil (avatar_privacy)
  Future<Profile> updateAvatarPrivacy(String privacyValue) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final response = await _supabaseService.client
        .from('profiles')
        .update({
          'avatar_privacy': privacyValue,
          'updated_at': DateTime.now().toIso8601String(),
        })
        .eq('id', userId)
        .select()
        .single();
    return Profile.fromJson(response);
  }

  // Perbarui preferensi privasi bio profil (bio_privacy)
  Future<Profile> updateBioPrivacy(String privacyValue) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final response = await _supabaseService.client
        .from('profiles')
        .update({
          'bio_privacy': privacyValue,
          'updated_at': DateTime.now().toIso8601String(),
        })
        .eq('id', userId)
        .select()
        .single();
    return Profile.fromJson(response);
  }

  // Update read_receipts_enabled preference
  Future<Profile> updateReadReceipts(bool enabled) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final response = await _supabaseService.client
        .from('profiles')
        .update({
          'read_receipts_enabled': enabled,
          'updated_at': DateTime.now().toIso8601String(),
        })
        .eq('id', userId)
        .select()
        .single();
    return Profile.fromJson(response);
  }

  // Update chat_invitation_mode preference
  Future<Profile> updateChatInvitationMode(String mode) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final response = await _supabaseService.client
        .from('profiles')
        .update({
          'chat_invitation_mode': mode,
          'updated_at': DateTime.now().toIso8601String(),
        })
        .eq('id', userId)
        .select()
        .single();
    return Profile.fromJson(response);
  }

  // Update default auto-delete (disappearing messages) hours
  Future<Profile> updateAutoDeleteDefault(int hours) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final response = await _supabaseService.client
        .from('profiles')
        .update({
          'auto_delete_default_hours': hours,
          'updated_at': DateTime.now().toIso8601String(),
        })
        .eq('id', userId)
        .select()
        .single();
    return Profile.fromJson(response);
  }

  // Enable 2FA: store TOTP secret and activate.
  Future<Profile> enableTwoFa(String secret) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');
    await _supabaseService.client.rpc('enable_2fa', params: {'secret': secret});
    final profile = await getProfile();
    if (profile == null) throw Exception('Profil tidak ditemukan');
    return profile;
  }

  // Disable 2FA: remove secret and deactivate (dengan verifikasi password).
  Future<Profile> disableTwoFa({String? password}) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('Not authenticated');

    final provider =
        _supabaseService.currentUser?.appMetadata['provider'] as String? ??
        'email';
    if (provider == 'email' && (password != null && password.isNotEmpty)) {
      final verified = await verifyPassword(password);
      if (!verified) throw Exception('Password konfirmasi salah.');
    }

    await _supabaseService.client.rpc('disable_2fa');
    final profile = await getProfile();
    if (profile == null) throw Exception('Profil tidak ditemukan');
    return profile;
  }

  /// Catat device login. Mengembalikan true jika device BERBEDA dari sebelumnya.
  Future<bool> recordLoginDevice(String deviceName) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) return false;
    try {
      final response = await _supabaseService.client.rpc(
        'record_login_device',
        params: {'device_name': deviceName},
      );
      return response == true;
    } catch (_) {
      return false;
    }
  }

  // Sign out
  Future<void> signOut() async {
    // Hapus FCM token dari server SEBELUM signout
    // Menggunakan DeviceRepository agar hanya token device ini yang dihapus
    // (bukan semua device user), mendukung multi-device.
    try {
      if (SupabaseService.isInitialized) {
        final repo = DeviceRepository(_supabaseService.client);
        await repo.clearFcmTokenForThisDevice();
      }
    } catch (_) {
      // Lanjutkan signout meskipun gagal clear token
    }

    try {
      final userId = _supabaseService.currentUserId;
      await save2faVerified(false, userId: userId);
      for (final base in const [
        'pin_hash',
        'duress_pin_hash',
        'decoy_pin_hash',
        'last_unlock_mode',
        'last_unlock_was_duress',
      ]) {
        if (userId != null && userId.isNotEmpty) {
          await _secureStorage
              .delete(key: _scopedKey(base, userId))
              .timeout(const Duration(seconds: 1));
        }
        await _secureStorage
            .delete(key: base)
            .timeout(const Duration(seconds: 1));
      }
    } catch (_) {}
    try {
      final userId = _supabaseService.currentUserId;
      if (userId != null) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('$_kProfileCachePrefix$userId');
        await prefs.remove('$_kHasPinSetPrefix$userId');
        await prefs.remove(_kHasPinSetKey);
      }
      E2eeService.instance.clearSession();
      GroupE2eeService.instance.clearSession();
      GroupKeyDistributionService.instance.clearSession();
      TurnCredentialsService.clearCache();
      await LocalMessageDatabase.instance.clearAll();
    } catch (_) {}

    if (SupabaseService.isInitialized) {
      await _supabaseService.client.auth.signOut();
    }
  }

  /// Menghapus akun pengguna secara permanen dengan re-autentikasi kata sandi.
  Future<void> deleteAccount({required String password}) =>
      deleteAccountWithVerification(password: password);

  /// Menghapus akun pengguna secara permanen dari server melalui Edge Function
  /// `delete-account` (wajib re-autentikasi kata sandi atau Google ID Token segar,
  /// mendukung jalur akun tersuspensi), lalu membersihkan tuntas seluruh PIN,
  /// kunci privat E2EE, brankas lokal, cache media, & sesi perangkat.
  Future<void> deleteAccountWithVerification({
    String? password,
    String? googleIdToken,
    bool suspendedDeletion = false,
    String? identifier,
    String? userId,
  }) async {
    final cleanPassword = password ?? '';
    final cleanGoogleToken = googleIdToken?.trim() ?? '';
    if (cleanPassword.isEmpty && cleanGoogleToken.isEmpty) {
      throw ArgumentError(
        'password atau googleIdToken wajib diisi untuk menghapus akun.',
      );
    }

    final effectiveUserId = userId ?? _supabaseService.currentUserId;
    final body = <String, dynamic>{
      if (cleanPassword.isNotEmpty) 'password': cleanPassword,
      if (cleanGoogleToken.isNotEmpty) 'googleIdToken': cleanGoogleToken,
      if (suspendedDeletion) 'suspendedDeletion': true,
      if (identifier != null && identifier.trim().isNotEmpty)
        'identifier': identifier.trim(),
    };

    final FunctionResponse res;
    try {
      res = await _supabaseService.client.functions.invoke(
        'delete-account',
        body: body,
      );
    } on FunctionException catch (e) {
      final details = e.details;
      if (details is Map) {
        final code = details['code']?.toString().trim() ?? 'DELETE_FAILED';
        final errMsg = details['error']?.toString().trim() ??
            e.reasonPhrase ??
            'Gagal menghapus akun di server.';
        throw Exception('$code: $errMsg');
      }
      throw Exception(
        'DELETE_FAILED: ${details?.toString() ?? e.reasonPhrase ?? 'Gagal menghapus akun di server.'}',
      );
    }

    if (res.status < 200 || res.status >= 300) {
      final data = res.data;
      if (data is Map) {
        final code = data['code']?.toString().trim() ?? 'DELETE_FAILED';
        final errMsg = data['error']?.toString().trim() ??
            'Gagal menghapus akun di server.';
        throw Exception('$code: $errMsg');
      }
      throw Exception(
        'DELETE_FAILED: Gagal menghapus akun di server (${res.status}).',
      );
    }

    if (res.data is Map && (res.data as Map)['deleted'] != true) {
      final data = res.data as Map;
      final code = data['code']?.toString().trim() ?? 'DELETE_FAILED';
      final errMsg = data['error']?.toString().trim() ??
          'Konfirmasi penghapusan akun dari server tidak valid.';
      throw Exception('$code: $errMsg');
    }

    await _performCompleteLocalAccountWipe(effectiveUserId);
  }

  /// Pembersihan lokal tuntas pasca penghapusan akun sukses (HA-08).
  /// Tiap komponen diisolasi agar kegagalan satu subsistem tidak menghentikan
  /// pemusnahan kunci/data subsistem lainnya.
  Future<void> _performCompleteLocalAccountWipe(String? userId) async {
    const secureKeysToDelete = <String>[
      'pin_hash',
      'duress_pin_hash',
      'decoy_pin_hash',
      'pin_attempts',
      'pin_locked_until',
      'last_unlock_mode',
      'last_unlock_was_duress',
      'mekaar_vault_failed_attempts',
      'mekaar_vault_locked_until',
      '2fa_verified_session',
    ];
    if (userId != null && userId.isNotEmpty) {
      await save2faVerified(false, userId: userId);
      for (final scopedBase in const [
        'pin_hash',
        'duress_pin_hash',
        'decoy_pin_hash',
        'pin_attempts',
        'pin_locked_until',
        'last_unlock_mode',
        'last_unlock_was_duress',
      ]) {
        try {
          await _secureStorage
              .delete(key: _scopedKey(scopedBase, userId))
              .timeout(const Duration(seconds: 1));
        } catch (_) {}
      }
    }
    for (final key in secureKeysToDelete) {
      try {
        await _secureStorage
            .delete(key: key)
            .timeout(const Duration(seconds: 1));
      } catch (e) {
        debugPrint('DeleteAccount wipe secure key ($key) warning: $e');
      }
    }

    if (userId != null && userId.isNotEmpty) {
      try {
        await E2eeService.instance.deleteLocalKeyForUser(userId);
      } catch (e) {
        debugPrint('DeleteAccount wipe X25519 key warning: $e');
        E2eeService.instance.clearSession();
      }

      try {
        await GroupE2eeService.instance.deleteLocalIdentity(userId: userId);
      } catch (e) {
        debugPrint('DeleteAccount wipe Ed25519 seed warning: $e');
        GroupE2eeService.instance.clearSession();
      }
    } else {
      E2eeService.instance.clearSession();
      GroupE2eeService.instance.clearSession();
    }

    try {
      GroupKeyDistributionService.instance.clearSession();
      TurnCredentialsService.clearCache();
    } catch (_) {}

    try {
      await LocalMessageDatabase.instance.clearAll();
    } catch (e) {
      debugPrint('DeleteAccount wipe LocalMessageDatabase warning: $e');
    }

    final cleanUserId = userId?.trim();
    if (cleanUserId == null || cleanUserId.isEmpty) {
      debugPrint(
        'DeleteAccount wipe WARN: userId kosong — melewatkan wipe brankas & secret per-UID (fail-closed B-7).',
      );
    } else {
      try {
        final wipeResult = await LocalVaultDatabase.instance.wipeAllSpaces(
          userId: cleanUserId,
        );
        if (!wipeResult.complete) {
          debugPrint(
            'DeleteAccount wipe Vault parsial: failedPaths=${wipeResult.failedPaths}, secretsWipeFailed=${wipeResult.secretsWipeFailed}',
          );
        }
      } catch (e) {
        debugPrint('DeleteAccount wipe LocalVaultDatabase warning: $e');
      }

      try {
        await DatabaseKeyService.instance.wipeScopedSecretsForUser(cleanUserId);
      } catch (e) {
        debugPrint('DeleteAccount wipeScopedSecretsForUser warning: $e');
      }
    }

    try {
      await LocalStorageUsageService().clearMediaCache(accountId: userId);
    } catch (e) {
      debugPrint('DeleteAccount wipe media cache warning: $e');
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      if (userId != null && userId.isNotEmpty) {
        await prefs.remove('$_kProfileCachePrefix$userId');
        await prefs.remove('$_kHasPinSetPrefix$userId');
        await prefs.remove('mekaar_vault_pin_lock_enabled_$userId');
      }
      await prefs.remove(_kHasPinSetKey);
      await prefs.remove('mekaar_vault_active_slots_list');
      await prefs.remove('mekaar_vault_pin_lock_enabled');
      for (final key in prefs.getKeys().toList()) {
        if ((userId != null &&
                (key.startsWith('e2ee_key_trust_${userId}_') ||
                    key.startsWith('pinned_rooms_${userId}_'))) ||
            key.startsWith('pr_v2_') ||
            key.startsWith('screen_protection_room_') ||
            key.startsWith('mekaar_vault_slot_name_') ||
            key.startsWith('pin_lock_')) {
          await prefs.remove(key);
        }
      }
    } catch (e) {
      debugPrint('DeleteAccount wipe SharedPreferences warning: $e');
    }

    try {
      if (SupabaseService.isInitialized) {
        await _supabaseService.client.auth.signOut();
      }
    } catch (e) {
      debugPrint('DeleteAccount signOut warning: $e');
    }
  }

  static const _kProfileCachePrefix = 'cached_profile_';
  static const _kHasPinSetPrefix = 'has_pin_set_';
  static const _kHasPinSetKey = 'has_pin_set';
  static const _kLastLocalAuthUserKey = 'last_local_auth_user_id';

  String _scopedKey(String baseKey, [String? userId]) {
    final uid = userId ?? _supabaseService.currentUserId;
    if (uid != null && uid.isNotEmpty) {
      return '${baseKey}_$uid';
    }
    return baseKey;
  }

  /// Membaca kunci secure storage terikat akun; key legacy tanpa scope hanya
  /// boleh dibaca bila terbukti milik akun yang sama (allowlist, PM-09).
  Future<String?> _readScopedSecureKey(
    String baseKey, {
    String? userId,
    Duration timeout = const Duration(seconds: 1),
  }) async {
    final uid = userId ?? _supabaseService.currentUserId;
    if (uid != null && uid.isNotEmpty) {
      final scopedVal = await _secureStorage
          .read(key: _scopedKey(baseKey, uid))
          .timeout(timeout);
      if (scopedVal != null && scopedVal.isNotEmpty) {
        return scopedVal;
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        final lastOwner = prefs.getString(_kLastLocalAuthUserKey);
        if (lastOwner == null || lastOwner.isEmpty || lastOwner != uid) {
          return null;
        }
      } catch (_) {
        return null;
      }
      return _secureStorage.read(key: baseKey).timeout(timeout);
    }
    return null;
  }

  /// Menghapus atau memigrasikan residu PIN, mode buka kunci, brankas, & cache
  /// sesi lama dengan pembuktian kepemilikan ketat (PM-09, T-E3-3, T-E3-4).
  ///
  /// - Saat `last_local_auth_user_id` kosong (skenario upgrade pra-per-UID):
  ///   material legacy HANYA dimigrasikan ke `<newUserId>` apabila kepemilikan
  ///   tunggal [newUserId] terbukti (ada jejak profil/kunci E2EE milik [newUserId]
  ///   atau sesi aktif cold-start, DAN tidak ada jejak UID lain di perangkat).
  ///   Jika tidak terbukti atau konflik dengan akun lain, material legacy
  ///   diperlakukan sebagai asing/tercemar dan dibersihkan sebelum menyimpan
  ///   `last_local_auth_user_id = newUserId`.
  Future<void> clearStaleLocalStateIfUserChanged(
    String newUserId, {
    bool isExistingColdSession = false,
  }) async {
    if (newUserId.isEmpty) return;
    const legacySecureKeys = <String>[
      'pin_hash',
      'duress_pin_hash',
      'decoy_pin_hash',
      'last_unlock_mode',
      'last_unlock_was_duress',
      'pin_attempts',
      'pin_locked_until',
      'mekaar_vault_failed_attempts',
      'mekaar_vault_locked_until',
      '2fa_verified_session',
    ];

    try {
      final prefs = await SharedPreferences.getInstance();
      final prevUserId = prefs.getString(_kLastLocalAuthUserKey);

      if (prevUserId == null || prevUserId.isEmpty) {
        final hasOwnProof = await _hasSoleLegacyOwnershipProof(
          prefs: prefs,
          userId: newUserId,
          isExistingColdSession: isExistingColdSession,
        );
        if (hasOwnProof) {
          for (final base in legacySecureKeys) {
            try {
              final legacyVal = await _secureStorage
                  .read(key: base)
                  .timeout(const Duration(seconds: 1));
              if (legacyVal != null && legacyVal.isNotEmpty) {
                final scopedKey = _scopedKey(base, newUserId);
                final existingScoped = await _secureStorage
                    .read(key: scopedKey)
                    .timeout(const Duration(seconds: 1));
                if (existingScoped == null || existingScoped.isEmpty) {
                  await _secureStorage
                      .write(key: scopedKey, value: legacyVal)
                      .timeout(const Duration(seconds: 1));
                }
              }
              await _secureStorage
                  .delete(key: base)
                  .timeout(const Duration(seconds: 1));
            } catch (_) {}
          }

          if (prefs.containsKey(_kHasPinSetKey) &&
              !prefs.containsKey('$_kHasPinSetPrefix$newUserId')) {
            final legacyHasPin = prefs.getBool(_kHasPinSetKey);
            if (legacyHasPin != null) {
              await prefs.setBool('$_kHasPinSetPrefix$newUserId', legacyHasPin);
            }
          }
          await prefs.remove(_kHasPinSetKey);

          const vaultLockBase = 'mekaar_vault_pin_lock_enabled';
          if (prefs.containsKey(vaultLockBase) &&
              !prefs.containsKey('${vaultLockBase}_$newUserId')) {
            final legacyVaultLock = prefs.getBool(vaultLockBase);
            if (legacyVaultLock != null) {
              await prefs.setBool(
                '${vaultLockBase}_$newUserId',
                legacyVaultLock,
              );
            }
          }
          await prefs.remove(vaultLockBase);

          try {
            await DatabaseKeyService.instance.migrateLegacyVaultSecretsToUser(
              newUserId,
            );
          } catch (_) {}
          try {
            await LocalVaultDatabase.instance
                .migrateLegacyVaultForVerifiedOwner(newUserId);
          } catch (_) {}
        } else {
          // Kepemilikan tidak terbukti atau konflik dengan akun lain -> bersihkan
          // material unscoped agar akun baru tidak mewarisi PIN/vault asing.
          for (final key in legacySecureKeys) {
            try {
              await _secureStorage
                  .delete(key: key)
                  .timeout(const Duration(seconds: 1));
            } catch (_) {}
          }
          await prefs.remove(_kHasPinSetKey);
          await prefs.remove('mekaar_vault_pin_lock_enabled');
          try {
            await DatabaseKeyService.instance.clearUnscopedLegacyVaultSecrets();
          } catch (_) {}
        }
        await prefs.setString(_kLastLocalAuthUserKey, newUserId);
        return;
      }

      if (prevUserId != newUserId) {
        for (final key in legacySecureKeys) {
          try {
            await _secureStorage
                .delete(key: key)
                .timeout(const Duration(seconds: 1));
          } catch (_) {}
        }
        for (final prevScoped in [
          _scopedKey('last_unlock_mode', prevUserId),
          _scopedKey('last_unlock_was_duress', prevUserId),
          _scopedKey('2fa_verified_session', prevUserId),
        ]) {
          try {
            await _secureStorage
                .delete(key: prevScoped)
                .timeout(const Duration(seconds: 1));
          } catch (_) {}
        }
        await prefs.remove(_kHasPinSetKey);
        E2eeService.instance.clearSession();
        GroupE2eeService.instance.clearSession();
        GroupKeyDistributionService.instance.clearSession();
        try {
          await LocalMessageDatabase.instance.clearAll();
        } catch (_) {}
        try {
          await LocalVaultDatabase.instance.close();
        } catch (_) {}
        try {
          await DatabaseKeyService.instance.clearPinlessMasterVaultUnlock(
            userId: prevUserId,
          );
          await DatabaseKeyService.instance.lockVault();
        } catch (_) {}
      }
      await prefs.setString(_kLastLocalAuthUserKey, newUserId);
    } catch (_) {}
  }

  Future<bool> _hasSoleLegacyOwnershipProof({
    required SharedPreferences prefs,
    required String userId,
    required bool isExistingColdSession,
  }) async {
    var hasProofForUser = isExistingColdSession ||
        prefs.containsKey('$_kProfileCachePrefix$userId');

    for (final k in prefs.getKeys()) {
      if (k.startsWith(_kProfileCachePrefix)) {
        final other = k.substring(_kProfileCachePrefix.length);
        if (other.isNotEmpty && other != userId) return false;
      } else if (k.startsWith(_kHasPinSetPrefix)) {
        final other = k.substring(_kHasPinSetPrefix.length);
        if (other.isNotEmpty && other != userId) return false;
      }
    }

    try {
      final e2eePriv = await _secureStorage
          .read(key: 'e2ee_identity_private_v1_$userId')
          .timeout(const Duration(seconds: 1));
      final edSeed = await _secureStorage
          .read(key: 'e2ee_ed25519_identity_seed_v1_$userId')
          .timeout(const Duration(seconds: 1));
      if ((e2eePriv != null && e2eePriv.isNotEmpty) ||
          (edSeed != null && edSeed.isNotEmpty)) {
        hasProofForUser = true;
      }
    } catch (_) {}

    try {
      final allSecure = await _secureStorage
          .readAll()
          .timeout(const Duration(seconds: 1));
      for (final key in allSecure.keys) {
        for (final prefix in const [
          'e2ee_identity_private_v1_',
          'e2ee_ed25519_identity_seed_v1_',
          'pin_hash_',
        ]) {
          if (key.startsWith(prefix)) {
            final other = key.substring(prefix.length);
            if (other.isNotEmpty && other != userId) return false;
          }
        }
      }
    } catch (_) {}

    return hasProofForUser;
  }

  /// Simpan atau hapus flag fast-cache status PIN di SharedPreferences (<1ms)
  Future<void> _setFastPinCache(String? userId, bool isSet) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (userId != null && userId.isNotEmpty) {
        await prefs.setBool('$_kHasPinSetPrefix$userId', isSet);
      }
      await prefs.setBool(_kHasPinSetKey, isSet);
    } catch (_) {}
  }

  /// Memuat profil dari disk lokal (SharedPreferences) secara offline-first (<5ms).
  Future<Profile?> getCachedProfile(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonStr = prefs.getString('$_kProfileCachePrefix$userId');
      if (jsonStr != null && jsonStr.isNotEmpty) {
        final Map<String, dynamic> map = jsonDecode(jsonStr);
        return Profile.fromJson(map);
      }
    } catch (_) {}
    return null;
  }

  /// AP-08: Kolom profil aman milik sendiri (menghilangkan `legal_hold_case_ref`
  /// agar referensi kasus investigasi internal tidak bocor ke klien biasa).
  static const String _safeOwnProfileColumns =
      'id, username, email, pin_hash, pin_locked_until, duress_pin_hash, '
      'has_pin, full_name, display_name, avatar_url, bio, created_at, '
      'updated_at, last_seen_privacy, avatar_privacy, bio_privacy, '
      'read_receipts_enabled, auto_delete_default_hours, two_fa_enabled, '
      'two_fa_secret, last_login_device, last_login_at, last_seen_at, '
      'e2ee_public_key, ed25519_identity_key, e2ee_key_backup, fcm_token, '
      'is_suspended, suspended_at, suspension_reason, is_admin, '
      'legal_hold_active, chat_invitation_mode, username_last_changed_at, '
      'last_security_event';

  /// Menyimpan profil pengguna ke disk lokal untuk startup cepat dan akses offline.
  /// Bidang kredensial sensitif & referensi kasus internal dilucuti (K-04, AP-08).
  Future<void> cacheProfile(Profile profile) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final safeProfileMap = Map<String, dynamic>.from(profile.toJson())
        ..['pin_hash'] = ''
        ..remove('duress_pin_hash')
        ..remove('two_fa_secret')
        ..remove('e2ee_key_backup')
        ..remove('legal_hold_case_ref');
      await prefs.setString(
        '$_kProfileCachePrefix${profile.id}',
        jsonEncode(safeProfileMap),
      );
      if (profile.pinHash.isNotEmpty) {
        unawaited(_setFastPinCache(profile.id, true));
      }
    } catch (_) {}
  }

  // Get current user profile from database with automatic local caching & fallback
  Future<Profile?> getProfile() async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) return null;

    try {
      final response = await _supabaseService.client
          .from('profiles')
          .select(_safeOwnProfileColumns)
          .eq('id', userId)
          .single();
      final profile = Profile.fromJson(response);
      unawaited(cacheProfile(profile));
      return profile;
    } catch (e) {
      return getCachedProfile(userId);
    }
  }

  // Hash PIN helper using Argon2id (offloaded to background isolate)
  Future<String> _hashPIN(String pin, {List<int>? salt}) async {
    // Generate salt if not provided
    final actualSalt =
        salt ??
        List<int>.generate(16, (i) => math.Random.secure().nextInt(256));

    return Isolate.run(() => _hashPinInIsolate(pin, actualSalt));
  }

  static Future<String> _hashPinInIsolate(String pin, List<int> salt) async {
    final argon2 = Argon2id(
      memory: 12000,
      iterations: 2,
      parallelism: 1,
      hashLength: 32,
    );
    final derivedKey = await argon2.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: salt,
    );

    final derivedBytes = await derivedKey.extractBytes();
    final saltBase64 = base64Encode(salt);
    final hashBase64 = base64Encode(derivedBytes);
    return '$saltBase64:$hashBase64';
  }

  // Helper to extract salt from stored hash
  List<int>? _extractSalt(String storedHash) {
    final parts = storedHash.split(':');
    if (parts.length == 2) {
      try {
        return base64Decode(parts[0]);
      } catch (_) {}
    }
    return null;
  }

  // Verify account password for sensitive actions (like PIN reset)
  Future<bool> verifyPassword(String password) async {
    final user = _supabaseService.client.auth.currentUser;
    final email = user?.email;
    if (email == null) return false;
    try {
      final res = await _supabaseService.client.auth.signInWithPassword(
        email: email,
        password: password,
      );
      return res.user != null;
    } catch (_) {
      return false;
    }
  }

  // Reset PIN (hancurkan hash lokal & remote agar user bisa setup PIN baru)
  Future<void> resetPIN() async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('User not logged in');

    try {
      final userId = _supabaseService.currentUserId;
      await save2faVerified(false, userId: userId);
      for (final base in const [
        'pin_hash',
        'duress_pin_hash',
        'decoy_pin_hash',
        'last_unlock_mode',
        'last_unlock_was_duress',
      ]) {
        if (userId != null && userId.isNotEmpty) {
          await _secureStorage
              .delete(key: _scopedKey(base, userId))
              .timeout(const Duration(seconds: 1));
        }
        await _secureStorage
            .delete(key: base)
            .timeout(const Duration(seconds: 1));
      }
    } catch (_) {}

    // Bersihkan fast cache SharedPreferences
    await _setFastPinCache(userId, false);

    try {
      await _supabaseService.client
          .from('profiles')
          .update({
            'has_pin': false,
            'pin_hash': '',
            'duress_pin_hash': null,
            'duress_enabled': false,
          })
          .eq('id', userId);
    } catch (_) {
      await _supabaseService.client
          .from('profiles')
          .update({
            'pin_hash': '',
            'duress_pin_hash': null,
            'duress_enabled': false,
          })
          .eq('id', userId);
    }
  }

  // Set PIN secara lokal di hardware secure storage; server hanya menyimpan boolean has_pin (K-04 Fase 2)
  Future<void> setPIN(String pin) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('User not logged in');

    final pinHash = await _hashPIN(pin);

    try {
      await _secureStorage
          .write(key: _scopedKey('pin_hash', userId), value: pinHash)
          .timeout(const Duration(seconds: 1));
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kLastLocalAuthUserKey, userId);
    } catch (_) {}

    // Simpan status PIN di Fast Local Cache (SharedPreferences)
    await _setFastPinCache(userId, true);

    // Hanya sinkronkan flag boolean has_pin non-rahasia (jangan pernah unggah pin_hash ke server)
    try {
      await _supabaseService.client
          .from('profiles')
          .update({'has_pin': true})
          .eq('id', userId);
    } catch (_) {}
  }

  /// Memeriksa apakah hash PIN lokal yang tersimpan masih menggunakan format legacy SHA-256 tanpa salt.
  Future<bool> hasLegacyUnsaltedPinHash() async {
    try {
      final storedHash = await _readScopedSecureKey('pin_hash');
      return storedHash != null &&
          storedHash.isNotEmpty &&
          !storedHash.contains(':');
    } catch (_) {
      return false;
    }
  }

  // Validate entered PIN strictly against local Argon2id verifier (K-04 Fase 2: no server fallback, hard-reject legacy SHA-256)
  Future<bool> validatePIN(String pin) => validatePinForUser(pin);

  Future<bool> validatePinForUser(String pin, {String? userId}) async {
    String? storedHash;
    try {
      storedHash = await _readScopedSecureKey('pin_hash', userId: userId);
    } catch (_) {}

    if (storedHash != null && storedHash.isNotEmpty) {
      // K-04 Fase 2: Tolak keras format legacy SHA-256 tanpa salt
      if (!storedHash.contains(':')) {
        return false;
      }

      final salt = _extractSalt(storedHash);
      final enteredHash = await _hashPIN(pin, salt: salt);
      return storedHash == enteredHash;
    }

    return false;
  }

  // Check if PIN has been set locally on this device (K-04 Fase 2: new devices setup local PIN)
  Future<bool> isPINSet() => isPinSetForUser();

  Future<bool> isPinSetForUser({
    String? userId,
    bool failClosed = false,
  }) async {
    final effectiveUserId = userId ?? _supabaseService.currentUserId;

    // 1. Fast path: Periksa cache sinkron/lokal SharedPreferences (<1ms, in-memory)
    //    Pada varian failClosed (gerbang destruktif), cache `false` TIDAK dipercaya;
    //    hanya cache `true` yang dapat menjadi fast-path sementara ketiadaan hash
    //    wajib diverifikasi ke FlutterSecureStorage tanpa menelan error.
    try {
      final prefs = await SharedPreferences.getInstance();
      if (effectiveUserId != null &&
          prefs.containsKey('$_kHasPinSetPrefix$effectiveUserId')) {
        final hasPin = prefs.getBool('$_kHasPinSetPrefix$effectiveUserId');
        if (hasPin == true || (!failClosed && hasPin != null)) {
          return hasPin!;
        }
      }
      final lastOwner = prefs.getString(_kLastLocalAuthUserKey);
      if (effectiveUserId != null &&
          effectiveUserId.isNotEmpty &&
          lastOwner != null &&
          lastOwner.isNotEmpty &&
          lastOwner == effectiveUserId &&
          prefs.containsKey(_kHasPinSetKey)) {
        final hasPin = prefs.getBool(_kHasPinSetKey);
        if (hasPin == true || (!failClosed && hasPin != null)) {
          return hasPin!;
        }
      }
    } catch (e) {
      if (failClosed) rethrow;
    }

    // 2. Hardware Keystore check (FlutterSecureStorage) dengan batas waktu 1.5 detik
    try {
      final localHash = await _readScopedSecureKey(
        'pin_hash',
        userId: effectiveUserId,
        timeout: const Duration(milliseconds: 1500),
      );
      if (localHash != null && localHash.isNotEmpty) {
        await _setFastPinCache(effectiveUserId, true);
        return true;
      }
    } catch (e) {
      if (failClosed) rethrow;
    }

    return false;
  }

  /// Gerbang PIN Master fail-closed untuk jalur hapus akun tersuspensi (B-2).
  /// Tidak pernah mempercayai cache `false` SharedPreferences; memverifikasi hash
  /// ke secure storage secara langsung dan menyilangkan [serverHasPin].
  Future<SuspendedPinGateDecision> evaluateSuspendedDeletePinGate({
    String? userId,
    bool? serverHasPin,
  }) async {
    final effectiveUserId = (userId ?? _supabaseService.currentUserId)?.trim();
    if (effectiveUserId == null || effectiveUserId.isEmpty) {
      return SuspendedPinGateDecision.blockVerificationError;
    }

    String? localHash;
    try {
      localHash = await _readScopedSecureKey(
        'pin_hash',
        userId: effectiveUserId,
        timeout: const Duration(milliseconds: 1500),
      );
    } catch (_) {
      return SuspendedPinGateDecision.blockVerificationError;
    }

    if (localHash != null && localHash.trim().isNotEmpty) {
      try {
        await _setFastPinCache(effectiveUserId, true);
      } catch (_) {}
      return SuspendedPinGateDecision.requireMasterPin;
    }

    bool? resolvedServerHasPin = serverHasPin;
    if (resolvedServerHasPin == null &&
        _supabaseService.currentUserId == effectiveUserId) {
      try {
        final profile = await getProfile();
        resolvedServerHasPin = profile?.hasPin;
      } catch (_) {
        resolvedServerHasPin = null;
      }
    }

    if (resolvedServerHasPin == true) {
      return SuspendedPinGateDecision.blockMissingLocalPin;
    }
    if (resolvedServerHasPin == false) {
      return SuspendedPinGateDecision.allowPasswordOrGoogleOnly;
    }

    // Gagal-tutup bila status has_pin server tidak diketahui dan hash lokal nihil.
    return SuspendedPinGateDecision.blockVerificationError;
  }

  // ── Duress PIN (PIN Paksaan) ──────────────────────────────
  // PIN terpisah yang, bila dimasukkan saat dipaksa, membuka aplikasi
  // normal namun diam-diam memicu SOS silent.

  Future<void> setDuressPIN(String pin) async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) throw Exception('User not logged in');

    final pinHash = await _hashPIN(pin);

    try {
      await _secureStorage
          .write(key: _scopedKey('duress_pin_hash', userId), value: pinHash)
          .timeout(const Duration(seconds: 1));
    } catch (_) {}

    // Hanya sinkronkan boolean duress_enabled (jangan pernah unggah duress_pin_hash ke server)
    try {
      await _supabaseService.client
          .from('profiles')
          .update({'duress_enabled': true})
          .eq('id', userId);
    } catch (_) {}
  }

  Future<bool> isDuressEnabled() async {
    try {
      final local = await _readScopedSecureKey('duress_pin_hash');
      if (local == 'none' || local == 'disabled') return false;
      if (local != null && local.isNotEmpty && local.contains(':')) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Menjaga status lokal duress_pin_hash tanpa pernah menimpa hash Argon2id lokal yang valid (K-04 Fase 2).
  Future<void> cacheDuressPinStatus(String? _) async {
    try {
      final existing = await _readScopedSecureKey('duress_pin_hash');
      if (existing != null && existing.contains(':')) {
        return;
      }
      if (existing == null || existing.isEmpty) {
        await _secureStorage
            .write(key: _scopedKey('duress_pin_hash'), value: 'none')
            .timeout(const Duration(seconds: 1));
      }
    } catch (_) {}
  }

  // Mengembalikan true bila [pin] cocok dengan duress PIN lokal (K-04 Fase 2: no server fallback, hard-reject legacy SHA-256).
  Future<bool> validateDuressPIN(String pin) async {
    String? storedHash;
    try {
      storedHash = await _readScopedSecureKey('duress_pin_hash');
    } catch (_) {}

    if (storedHash == 'none' || storedHash == 'disabled') {
      return false;
    }

    if (storedHash != null && storedHash.isNotEmpty && storedHash != 'none') {
      if (!storedHash.contains(':')) {
        return false;
      }

      final salt = _extractSalt(storedHash);
      final enteredHash = await _hashPIN(pin, salt: salt);
      return storedHash == enteredHash;
    }

    return false;
  }

  Future<void> saveDuressUnlockStatus(bool wasDuress) async {
    try {
      final scoped = _scopedKey('last_unlock_was_duress');
      if (wasDuress) {
        await _secureStorage.write(key: scoped, value: 'true');
      } else {
        await _secureStorage.delete(key: scoped);
        await _secureStorage.delete(key: 'last_unlock_was_duress');
      }
    } catch (_) {}
  }

  Future<bool> getDuressUnlockStatus() async {
    try {
      final val = await _readScopedSecureKey('last_unlock_was_duress');
      return val == 'true';
    } catch (_) {
      return false;
    }
  }

  Future<void> disableDuressPIN() async {
    final userId = _supabaseService.currentUserId;
    if (userId == null) return;
    try {
      await _secureStorage
          .write(key: _scopedKey('duress_pin_hash', userId), value: 'none')
          .timeout(const Duration(seconds: 1));
      await _secureStorage
          .delete(key: 'duress_pin_hash')
          .timeout(const Duration(seconds: 1));
    } catch (_) {}
    try {
      await _supabaseService.client
          .from('profiles')
          .update({'duress_enabled': false, 'duress_pin_hash': null})
          .eq('id', userId);
    } catch (_) {}
  }

  // ── Decoy PIN (PIN Tamu / Decoy) ──────────────────────────
  // PIN terpisah yang digunakan saat meminjamkan ponsel ke pihak ketiga.
  // Membuka database decoy lokal tanpa memicu sinyal darurat SOS.

  Future<void> setDecoyPIN(String pin) async {
    final pinHash = await _hashPIN(pin);
    try {
      await _secureStorage
          .write(key: _scopedKey('decoy_pin_hash'), value: pinHash)
          .timeout(const Duration(seconds: 1));
    } catch (_) {}
  }

  Future<bool> isDecoyEnabled() async {
    try {
      final local = await _readScopedSecureKey('decoy_pin_hash');
      return local != null && local.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<bool> validateDecoyPIN(String pin) async {
    String? storedHash;
    try {
      storedHash = await _readScopedSecureKey('decoy_pin_hash');
    } catch (_) {}

    if (storedHash != null && storedHash.isNotEmpty) {
      if (!storedHash.contains(':')) {
        return false;
      }
      final salt = _extractSalt(storedHash);
      final enteredHash = await _hashPIN(pin, salt: salt);
      return storedHash == enteredHash;
    }
    return false;
  }

  Future<void> disableDecoyPIN() async {
    try {
      await _secureStorage
          .delete(key: _scopedKey('decoy_pin_hash'))
          .timeout(const Duration(seconds: 1));
      await _secureStorage
          .delete(key: 'decoy_pin_hash')
          .timeout(const Duration(seconds: 1));
    } catch (_) {}
  }

  // ── Unlock Mode Persistence ──────────────────────────────
  Future<void> saveUnlockMode(String mode) async {
    try {
      await _secureStorage.write(
        key: _scopedKey('last_unlock_mode'),
        value: mode,
      );
      if (mode == 'duress') {
        await _secureStorage.write(
          key: _scopedKey('last_unlock_was_duress'),
          value: 'true',
        );
      } else {
        await _secureStorage.delete(key: _scopedKey('last_unlock_was_duress'));
        await _secureStorage.delete(key: 'last_unlock_was_duress');
      }
    } catch (_) {}
  }

  Future<String> getUnlockMode() async {
    try {
      final mode = await _readScopedSecureKey('last_unlock_mode');
      if (mode != null && mode.isNotEmpty) return mode;
      final duress = await _readScopedSecureKey('last_unlock_was_duress');
      if (duress == 'true') return 'duress';
      return 'master';
    } catch (_) {
      return 'master';
    }
  }

  /// Dapatkan waktu server terverifikasi (UTC) untuk menghindari manipulasi jam lokal
  Future<DateTime> getServerTime() async {
    try {
      if (SupabaseService.isInitialized) {
        final res = await _supabaseService.client.rpc('get_server_time');
        if (res != null) {
          return DateTime.parse(res as String).toUtc();
        }
      }
    } catch (_) {}
    return DateTime.now().toUtc();
  }

  // ── Persistent PIN Lockout & 2FA State ──────────────────────
  Future<void> savePinLockout(int attempts, DateTime? lockedUntil) async {
    try {
      await _secureStorage.write(
        key: 'pin_attempts',
        value: attempts.toString(),
      );
      if (lockedUntil != null) {
        await _secureStorage.write(
          key: 'pin_locked_until',
          value: lockedUntil.toUtc().toIso8601String(),
        );
      } else {
        await _secureStorage.delete(key: 'pin_locked_until');
      }
    } catch (e) {
      debugPrint('Error saving PIN lockout state: $e');
    }
  }

  Future<Map<String, dynamic>> getPinLockout() async {
    try {
      final attemptsStr = await _secureStorage.read(key: 'pin_attempts');
      final lockedUntilStr = await _secureStorage.read(key: 'pin_locked_until');

      final attempts = int.tryParse(attemptsStr ?? '0') ?? 0;
      DateTime? lockedUntil;
      if (lockedUntilStr != null && lockedUntilStr.isNotEmpty) {
        lockedUntil = DateTime.tryParse(lockedUntilStr)?.toUtc();
      }

      return {'attempts': attempts, 'lockedUntil': lockedUntil};
    } catch (_) {
      return {'attempts': 0, 'lockedUntil': null};
    }
  }

  Future<void> clearPinLockout() async {
    try {
      await _secureStorage.delete(key: 'pin_attempts');
      await _secureStorage.delete(key: 'pin_locked_until');
    } catch (_) {}
  }

  String _twoFaVerifiedKey([String? userId]) {
    final uid = userId ?? _supabaseService.currentUserId;
    if (uid != null && uid.isNotEmpty) {
      return '2fa_verified_session_$uid';
    }
    return '2fa_verified_session';
  }

  Future<void> save2faVerified(bool verified, {String? userId}) async {
    try {
      final key = _twoFaVerifiedKey(userId);
      if (verified) {
        await _secureStorage.write(key: key, value: 'true');
      } else {
        await _secureStorage.delete(key: key);
        await _secureStorage.delete(key: '2fa_verified_session');
      }
    } catch (_) {}
  }

  Future<bool> is2faVerified({String? userId}) async {
    try {
      final val = await _secureStorage.read(key: _twoFaVerifiedKey(userId));
      return val == 'true';
    } catch (_) {
      return false;
    }
  }
}
