# Konfigurasi Supabase Auth & Sinkronisasi Dashboard (PM-04 / PM-07)

Dokumen ini mencatat konfigurasi autentikasi yang berada di repositori (`supabase/config.toml` & `supabase/templates/recovery.html`) serta perbedaan yang wajib disamakan pada **Supabase Hosted Dashboard** karena `supabase/config.toml` tidak otomatis mendorong perubahan Auth URL/Template ke proyek hosted tanpa `config push` / pengaturan manual di Dashboard.

## 1. Pengaturan di Repositori

- **Deep link allowlist (`supabase/config.toml`):**
  - `additional_redirect_urls = ["https://127.0.0.1:3000", "mekaarchat://reset-password"]`
  - Android: `<intent-filter>` skema `mekaarchat`, host `reset-password` di `android/app/src/main/AndroidManifest.xml`.
  - iOS: `CFBundleURLTypes` skema `mekaarchat` di `ios/Runner/Info.plist`.
- **OTP & Rate Limit (`supabase/config.toml`):**
  - `otp_length = 6`
  - `otp_expiry = 900` (15 menit)
  - `max_frequency = "60s"`
- **Templat Email Pemulihan (`supabase/config.toml` & `supabase/templates/recovery.html`):**
  - `[auth.email.template.recovery]`
  - `subject = "Pemulihan Kata Sandi MEKAAR"`
  - `content_path = "./supabase/templates/recovery.html"` (memuat `{{ .ConfirmationURL }}` dan `{{ .Token }}`).
- **Catatan `site_url` (`127.0.0.1:3000`):**
  - Nilai `site_url = "http://127.0.0.1:3000"` di `supabase/config.toml` hanya berlaku untuk instance lokal `supabase start`.
  - Untuk environment hosted/produksi, nilai ini **tidak dipakai** dan wajib disetel melalui Supabase Dashboard (atau CLI `supabase config push` setelah disesuaikan dengan domain produksi).

## 2. Checklist Penyamaan Supabase Hosted Dashboard

Setiap kali deploy ke proyek Supabase hosted, pastikan item berikut sesuai:

- [ ] **Authentication -> URL Configuration -> Site URL:** Diisi URL domain aplikasi/portal resmi produksi (bukan `http://127.0.0.1:3000`).
- [ ] **Authentication -> URL Configuration -> Redirect URLs:** Mencantumkan `mekaarchat://reset-password` secara persis.
- [ ] **Authentication -> Providers -> Email:**
  - `Mailer OTP Expiration`: `900` detik (15 menit).
  - `Minimum interval between per-user emails`: `60` detik.
  - `Minimum password length`: `>= 6`.
- [ ] **Authentication -> Email Templates -> Reset Password:**
  - Subject: `Pemulihan Kata Sandi MEKAAR`
  - Body HTML: Disalin persis dari `supabase/templates/recovery.html` (memuat tombol tautan `{{ .ConfirmationURL }}` dan kode 6-digit `{{ .Token }}`).
- [ ] **Edge Function `request-password-reset`:**
  - Sudah di-deploy (`npx supabase functions deploy request-password-reset`) dan memiliki secret `SUPABASE_URL`, `SUPABASE_ANON_KEY`, dan `SUPABASE_SERVICE_ROLE_KEY`.
- [ ] **Uji End-to-End Pasca-Deploy (Bukti Live):**
  - Kirim permintaan reset dengan username, cek email nyata berisi tautan `mekaarchat://reset-password` dan OTP 6-digit, serta verifikasi salah satu jalur berhasil memperbarui kata sandi hingga login ulang berhasil.
