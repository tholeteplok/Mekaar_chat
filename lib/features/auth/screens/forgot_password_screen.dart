import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:solar_icons/solar_icons.dart';

import '../../../core/constants/colors.dart';
import '../../../core/constants/dimensions.dart';
import '../../../core/constants/typography.dart';
import '../../../core/routes/app_routes.dart';
import '../../../core/services/haptic_service.dart';
import '../../../core/widgets/custom_app_bar.dart';
import '../../../core/widgets/mekaar_scaffold.dart';
import '../../../core/widgets/mekaar_snackbar.dart';
import '../providers/auth_provider.dart';

class ForgotPasswordScreen extends ConsumerStatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  ConsumerState<ForgotPasswordScreen> createState() =>
      _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState
    extends ConsumerState<ForgotPasswordScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _otpEmailController = TextEditingController();
  final _otpController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  bool _isLoading = false;
  bool _showOtpFallback = false;
  String _resolvedEmail = '';
  bool _obscureNewPassword = true;
  bool _obscureConfirmPassword = true;
  int _resendCooldownSeconds = 0;
  Timer? _cooldownTimer;

  void _startResendCooldown() {
    _cooldownTimer?.cancel();
    setState(() => _resendCooldownSeconds = 60);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_resendCooldownSeconds <= 1) {
        timer.cancel();
        setState(() => _resendCooldownSeconds = 0);
      } else {
        setState(() => _resendCooldownSeconds--);
      }
    });
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _emailController.dispose();
    _otpEmailController.dispose();
    _otpController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submitRequest() async {
    if (_isLoading || _resendCooldownSeconds > 0 || !_formKey.currentState!.validate()) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _isLoading = true);

    final input = _emailController.text.trim();
    try {
      final email = await ref.read(authProvider.notifier).sendPasswordReset(input);

      if (!mounted) return;

      // PM-06: Jangan tampilkan pesan sukses palsu bila server/jaringan gagal
      final authError = ref.read(authProvider).error;
      if (authError != null && authError.isNotEmpty) {
        MekaarSnackbar.error(context, authError);
        return;
      }

      HapticService.trigger(MekaarHapticIntent.success);
      _startResendCooldown();
      if (email != null && email.contains('@')) {
        _resolvedEmail = email;
        _otpEmailController.text = email;
      } else if (input.contains('@')) {
        _resolvedEmail = input;
        _otpEmailController.text = input;
      }

      MekaarSnackbar.success(
        context,
        'Jika akun terdaftar, tautan dan kode pemulihan telah dikirim ke email Anda.',
      );
    } catch (e) {
      if (!mounted) return;
      MekaarSnackbar.error(context, 'Gagal mengirim email reset: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _submitOtpFallback() async {
    if (_isLoading || !_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _isLoading = true);

    try {
      final email = _otpEmailController.text.trim();
      final otp = _otpController.text.trim();
      final newPassword = _newPasswordController.text.trim();

      final success = await ref
          .read(authProvider.notifier)
          .confirmPasswordReset(
            email: email,
            token: otp,
            newPassword: newPassword,
          );

      if (!mounted) return;

      if (success) {
        HapticService.trigger(MekaarHapticIntent.success);
        MekaarSnackbar.success(
          context,
          'Password berhasil diperbarui! Silakan masuk dengan password baru.',
        );
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.login,
          (route) => false,
        );
      } else {
        final error =
            ref.read(authProvider).error ?? 'Gagal memperbarui password';
        MekaarSnackbar.error(context, error);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textPrimary = MekaarColors.textPrimaryOf(context);
    final textSecondary = MekaarColors.textSecondaryOf(context);
    final textMuted = MekaarColors.textMutedOf(context);
    final surface2Color = MekaarColors.surface2Of(context);
    final cardBorder = MekaarColors.cardBorderOf(context);

    return MekaarScaffold(
      flat: true,
      appBar: CustomAppBar(
        title: 'Lupa Password',
        onBackPress: () => Navigator.pop(context),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 12),
                const Icon(
                  SolarIconsBold.lockPassword,
                  color: AppColors.blue,
                  size: 44,
                ),
                const SizedBox(height: 20),
                Text(
                  _showOtpFallback ? 'Reset dengan OTP' : 'Lupa Password?',
                  style: MekaarTypography.displayLG.copyWith(
                    color: textPrimary,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _showOtpFallback
                      ? 'Masukkan alamat email akun, kode 6-digit OTP, dan password baru Anda.'
                      : 'Masukkan alamat email atau username terdaftar Anda. Kami akan mengirimkan link pemulihan password.',
                  style: TextStyle(
                    color: textSecondary,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 32),
                if (!_showOtpFallback) ...[
                  TextFormField(
                    controller: _emailController,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [
                      AutofillHints.email,
                      AutofillHints.username,
                    ],
                    style: TextStyle(color: textPrimary),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: surface2Color,
                      hintText: 'Email atau Username',
                      hintStyle: TextStyle(color: textMuted),
                      prefixIcon: Icon(
                        SolarIconsOutline.user,
                        size: 20,
                        color: textSecondary,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: const BorderSide(
                          color: AppColors.blue,
                          width: 1.5,
                        ),
                      ),
                    ),
                    validator: (v) {
                      final input = v?.trim() ?? '';
                      if (input.isEmpty) {
                        return 'Email atau username tidak boleh kosong';
                      }
                      return null;
                    },
                    onFieldSubmitted: (_) => _submitRequest(),
                  ),
                  const SizedBox(height: 32),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton(
                      onPressed: (_isLoading || _resendCooldownSeconds > 0)
                          ? null
                          : _submitRequest,
                      style: ElevatedButton.styleFrom(
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2.5,
                              ),
                            )
                          : Text(
                              _resendCooldownSeconds > 0
                                  ? 'Kirim ulang (${_resendCooldownSeconds}d)'
                                  : 'Kirim Link Reset',
                            ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Center(
                    child: TextButton(
                      onPressed: () {
                        if (_otpEmailController.text.trim().isEmpty) {
                          if (_resolvedEmail.contains('@')) {
                            _otpEmailController.text = _resolvedEmail;
                          } else if (_emailController.text.trim().contains('@')) {
                            _otpEmailController.text =
                                _emailController.text.trim();
                          }
                        }
                        setState(() => _showOtpFallback = true);
                      },
                      child: const Text(
                        'Punya Kode OTP 6-Digit? Masukkan manual',
                        style: TextStyle(
                          color: AppColors.blue,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ] else ...[
                  TextFormField(
                    controller: _otpEmailController,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    style: TextStyle(color: textPrimary),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: surface2Color,
                      hintText: 'Alamat Email Terdaftar',
                      hintStyle: TextStyle(color: textMuted),
                      prefixIcon: Icon(
                        SolarIconsOutline.letter,
                        size: 20,
                        color: textSecondary,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: const BorderSide(
                          color: AppColors.blue,
                          width: 1.5,
                        ),
                      ),
                    ),
                    validator: (v) {
                      final e = v?.trim() ?? '';
                      if (e.isEmpty || !e.contains('@')) {
                        return 'Masukkan alamat email yang valid';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _otpController,
                    keyboardType: TextInputType.number,
                    autofillHints: const [AutofillHints.oneTimeCode],
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    textAlign: TextAlign.center,
                    style: MekaarTypography.headingMD.copyWith(
                      color: textPrimary,
                      letterSpacing: 4,
                    ),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: surface2Color,
                      hintText: 'Kode OTP 6-Digit',
                      hintStyle: TextStyle(
                        color: textMuted,
                        letterSpacing: 2,
                      ),
                      prefixIcon: Icon(
                        SolarIconsOutline.shieldKeyhole,
                        size: 20,
                        color: textSecondary,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: const BorderSide(
                          color: AppColors.blue,
                          width: 1.5,
                        ),
                      ),
                    ),
                    validator: (v) {
                      final otp = v?.trim() ?? '';
                      if (otp.length != 6) {
                        return 'Masukkan 6 digit kode OTP';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _newPasswordController,
                    obscureText: _obscureNewPassword,
                    style: TextStyle(color: textPrimary),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: surface2Color,
                      hintText: 'Password Baru',
                      hintStyle: TextStyle(color: textMuted),
                      prefixIcon: Icon(
                        SolarIconsOutline.lock,
                        size: 20,
                        color: textSecondary,
                      ),
                      suffixIcon: IconButton(
                        tooltip: _obscureNewPassword
                            ? 'Tampilkan kata sandi'
                            : 'Sembunyikan kata sandi',
                        icon: Icon(
                          _obscureNewPassword
                              ? SolarIconsOutline.eyeClosed
                              : SolarIconsOutline.eye,
                          size: 20,
                          color: textSecondary,
                        ),
                        onPressed: () => setState(
                          () => _obscureNewPassword = !_obscureNewPassword,
                        ),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: const BorderSide(
                          color: AppColors.blue,
                          width: 1.5,
                        ),
                      ),
                    ),
                    validator: (v) {
                      final p = v?.trim() ?? '';
                      if (p.length < 6) {
                        return 'Password minimal 6 karakter';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _confirmPasswordController,
                    obscureText: _obscureConfirmPassword,
                    style: TextStyle(color: textPrimary),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: surface2Color,
                      hintText: 'Konfirmasi Password Baru',
                      hintStyle: TextStyle(color: textMuted),
                      prefixIcon: Icon(
                        SolarIconsOutline.lockPassword,
                        size: 20,
                        color: textSecondary,
                      ),
                      suffixIcon: IconButton(
                        tooltip: _obscureConfirmPassword
                            ? 'Tampilkan konfirmasi kata sandi'
                            : 'Sembunyikan konfirmasi kata sandi',
                        icon: Icon(
                          _obscureConfirmPassword
                              ? SolarIconsOutline.eyeClosed
                              : SolarIconsOutline.eye,
                          size: 20,
                          color: textSecondary,
                        ),
                        onPressed: () => setState(
                          () =>
                              _obscureConfirmPassword = !_obscureConfirmPassword,
                        ),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: BorderSide(color: cardBorder),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MekaarRadius.sm),
                        borderSide: const BorderSide(
                          color: AppColors.blue,
                          width: 1.5,
                        ),
                      ),
                    ),
                    validator: (v) {
                      if ((v?.trim() ?? '') !=
                          _newPasswordController.text.trim()) {
                        return 'Konfirmasi password tidak cocok';
                      }
                      return null;
                    },
                    onFieldSubmitted: (_) => _submitOtpFallback(),
                  ),
                  const SizedBox(height: 32),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _submitOtpFallback,
                      style: ElevatedButton.styleFrom(
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2.5,
                              ),
                            )
                          : const Text('Perbarui Password'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Center(
                    child: TextButton(
                      onPressed: () {
                        setState(() => _showOtpFallback = false);
                      },
                      child: const Text(
                        'Kembali ke Kirim Link Reset',
                        style: TextStyle(
                          color: AppColors.blue,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
