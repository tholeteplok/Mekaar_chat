# Audit Aksesibilitas `GestureDetector` — MEKAAR 3.0

Dokumen ini mencatat seluruh **74** kemunculan `GestureDetector(` di direktori `lib/` sebagai baseline permanen Gelombang 5 (Sub-paket P5B, T-P5-3 & T-E3-2). Penambahan atau perubahan baris/kategori yang memakai `GestureDetector(` wajib disertai pembaruan audit ini dan dijaga secara otomatis oleh scanner leksikal (`wave5_p5b_scale_call_keyboard_test.dart`).

## Ringkasan Kategori

| Kategori | Jumlah | Penjelasan |
| --- | ---: | --- |
| **Fokusabel Interaktif** | 61 | Kontrol dengan aksi utama ketuk/tahan (`onTap`/`onLongPress`) yang dibungkus `MekaarFocusable` (`FocusableActionDetector` + aktivasi `Enter`/`Space` + cincin fokus kontras tinggi) dan/atau `Semantics(button: true, onTap: ...)`. |
| **Gestur Khusus Non-Tap + Alternatif** | 13 | Gestur geser/tarik/cubit/tahan/ketuk-ganda (*pan*, *drag*, *swipe*, *tap-focus* kamera, *pocket-lock*) yang secara inheren membutuhkan gerakan kontinyu, koordinat layar, atau proteksi sentuhan tak disengaja; kontrol berisiko tinggi (SOS, Terima/Tolak Panggilan, Balas Pesan, Hapus Rekam, Batal Edit/Balas, Buka Kunci Layar Darurat) tetap memiliki aksi tombol/semantik alternatif. |

---

## 1. Komponen Inti (`lib/core/`) — 32 kemunculan

| File | Baris | Aksi & Fungsi | Kategori | Dukungan Keyboard & Pembaca Layar |
| --- | ---: | --- | --- | --- |
| `lib/core/widgets/animations.dart` | 134 | `PressableScale` (tap & longPress) | Fokusabel Interaktif | Didelegasikan ke `MekaarFocusable` (aktif untuk `onTap` maupun `onLongPress`) + `MekaarColors.navActiveInkOf`. |
| `lib/core/widgets/avatar_crop_screen.dart` | 377 | Pan & drag bingkai potong avatar | Gestur Khusus Non-Tap + Alternatif | Gestur pan bidang 2D; aksi final (`Terapkan`) & batal tersedia sebagai tombol standar TopBar/aksi. |
| `lib/core/widgets/bubbles/image_bubble.dart` | 159 | Buka foto sekali lihat | Fokusabel Interaktif | `Semantics(button: true, image: true, onTap: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/bubbles/image_bubble.dart` | 277 | Info foto kedaluwarsa (>7 hari) | Fokusabel Interaktif | `Semantics(button: isExpired)` + `MekaarFocusable(enabled: isExpired)`. |
| `lib/core/widgets/bubbles/image_bubble.dart` | 454 | Buka foto penuh (mode komik tanpa caption) | Fokusabel Interaktif | `Semantics(button: true, image: true, onTap: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/bubbles/image_bubble.dart` | 488 | Buka foto penuh (tanpa caption) | Fokusabel Interaktif | `Semantics(button: true, image: true, onTap: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/bubbles/image_bubble.dart` | 557 | Buka foto penuh (dengan caption) | Fokusabel Interaktif | `Semantics(button: true, image: true, onTap: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/bubbles/media_album_bubble.dart` | 173 | Seleksi/menu konteks bubble album | Fokusabel Interaktif | `MekaarFocusable(enabled: canFocusBubble)` saat mode pilih atau `onSelectionLongPress`. |
| `lib/core/widgets/bubbles/media_album_bubble.dart` | 313 | Buka profil pengirim pada album | Fokusabel Interaktif | `Semantics(button: onSenderTap != null, onTap: ...)` + `MekaarFocusable` + hit target >= 48dp. |
| `lib/core/widgets/bubbles/media_album_bubble.dart` | 500 | Buka item foto ke-n pada kolase | Fokusabel Interaktif | `Semantics(button: true, image: true, onTap: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/bubbles/message_context_menu.dart` | 85 | Pilih reaksi cepat emoji | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/core/widgets/bubbles/reactions_strip.dart` | 105 | Ketuk/tahan chip reaksi emoji | Fokusabel Interaktif | `Semantics(button: true, onTap: ..., onLongPress: ...)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/core/widgets/bubbles/video_bubble.dart` | 417 | Putar pesan video | Fokusabel Interaktif | `Semantics(button: true, onTap: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/bubbles/voice_bubble_player.dart` | 365 | `onTapUp` seek waveform pesan suara | Gestur Khusus Non-Tap + Alternatif | `Semantics(slider: true, increasedValue, decreasedValue, onIncrease, onDecrease)`. |
| `lib/core/widgets/chat_bubble.dart` | 486 | Ketuk nama pengirim (gelembung standar) | Fokusabel Interaktif | `Semantics(button: ..., onTap: ...)` + `MekaarFocusable` + hit target >= 48dp. |
| `lib/core/widgets/chat_bubble.dart` | 671 | Ketuk nama pengirim (gelembung komik/preset) | Fokusabel Interaktif | `Semantics(button: ..., onTap: ...)` + `MekaarFocusable` + hit target >= 48dp. |
| `lib/core/widgets/chat_bubble.dart` | 792 | Menu konteks/seleksi gelembung pesan | Fokusabel Interaktif | `MekaarFocusable` mengaktifkan menu konteks atau seleksi via `Enter`/`Space`. |
| `lib/core/widgets/chat_bubble.dart` | 1407 | Lompat ke pesan yang dibalas (*quoted reply*) | Fokusabel Interaktif | `Semantics(button: true, onTap: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/comic_theme_widgets.dart` | 109 | `ComicPortraitFrame` ketuk profil | Fokusabel Interaktif | `Semantics(button: true, onTap: ...)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/core/widgets/comic_theme_widgets.dart` | 301 | `ComicFlashbackBox` lompat ke balasan | Fokusabel Interaktif | `Semantics(button: true, onTap: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/comic_theme_widgets.dart` | 413 | `ComicStarburstBadge` reaksi emoji | Fokusabel Interaktif | `Semantics(button: true, onTap: ..., onLongPress: ...)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/core/widgets/comic_theme_widgets.dart` | 653 | `ComicNameplate` ketuk profil pengirim | Fokusabel Interaktif | `Semantics(button: true, onTap: ...)` + `MekaarFocusable` + hit target >= 48dp. |
| `lib/core/widgets/custom_app_bar.dart` | 158 | Avatar header material (`_buildMaterialHeader`) | Fokusabel Interaktif | `Semantics(button: ..., onTap: ...)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/core/widgets/custom_app_bar.dart` | 493 | Avatar header standar (`_buildStandard`) | Fokusabel Interaktif | `Semantics(button: ..., onTap: ...)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/core/widgets/hold_to_confirm_button.dart` | 133 | Tahan N detik untuk konfirmasi darurat | Gestur Khusus Non-Tap + Alternatif | Dibungkus `Semantics(button: true, onTap: _handleSemanticActivate)` agar aktivasi 1-ketuk/pembaca layar tersedia. |
| `lib/core/widgets/mekaar_in_app_notification_banner.dart` | 174 | Ketuk spanduk notifikasi dalam aplikasi | Fokusabel Interaktif | `Semantics(container: true, button: ...)` + `MekaarFocusable`. |
| `lib/core/widgets/mekaar_map_preview.dart` | 123 | Ketuk pratinjau peta read-only | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/core/widgets/mekaar_sliding_segment_bar.dart` | 128 | Pilih tab segmen | Fokusabel Interaktif | `Semantics(selected: ..., button: true)` + `MekaarFocusable`. |
| `lib/core/widgets/mekaar_tab_header.dart` | 173 | Hapus kata kunci pencarian (`X`) | Fokusabel Interaktif | `Semantics(button: hasSearchText, onTap: ...)` + `MekaarFocusable(enabled: hasSearchText)` + hit target >= 48x48dp. |
| `lib/core/widgets/mekaar_tab_header.dart` | 213 | Tutup bilah pencarian (`Batal`) | Fokusabel Interaktif | `Semantics(button: true, onTap: ...)` + `MekaarFocusable` + hit target >= 48dp. |
| `lib/core/widgets/scroll_to_bottom_button.dart` | 49 | Gulir ke pesan terbaru | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable(enabled: visible)` + hit target >= 48x48dp. |
| `lib/core/widgets/sos_button.dart` | 285 | Tahan 3 detik picu SOS | Gestur Khusus Non-Tap + Alternatif | Dibungkus `Semantics(button: true, onTap: _handleSemanticActivate)` sebagai aktivasi alternatif pembaca layar. |

---

## 2. Fitur Aplikasi (`lib/features/`) — 42 kemunculan

| File | Baris | Aksi & Fungsi | Kategori | Dukungan Keyboard & Pembaca Layar |
| --- | ---: | --- | --- | --- |
| `lib/features/auth/screens/onboarding_screen.dart` | 339 | Indikator titik halaman onboarding | Fokusabel Interaktif | `Semantics(button: true, selected: ...)` + `MekaarFocusable` + tombol utama `Lanjut`/`Mulai`. |
| `lib/features/auth/widgets/mekaar_lottie_parallax_item.dart` | 127 | Ketuk maskot Mika pada panggung onboarding | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/chat/screens/call_screen.dart` | 1583 | Toggle tampil/sembunyi kontrol saat video aktif | Fokusabel Interaktif | `Semantics(button: _canHideControls, onTap: ...)` + `MekaarFocusable` + kontrol selalu tampil saat `accessibleNavigation` aktif. |
| `lib/features/chat/screens/call_screen.dart` | 1878 | Geser & snap PiP self-view video | Gestur Khusus Non-Tap + Alternatif | Gestur pan posisi visual jendela kecil; tidak menghalangi tombol kamera/audio. |
| `lib/features/chat/screens/call_screen.dart` | 2383 | Geser & snap kartu panggilan PiP mengambang | Gestur Khusus Non-Tap + Alternatif | Gestur pan posisi overlay; perbesar tersedia via `Semantics(button: true, onTap: widget.onMaximize)` & tutup panggilan via `_buildMiniHangupButton` (`InkWell` ber-`Semantics`). |
| `lib/features/chat/screens/chat_screen.dart` | 2776 | Banner perubahan kunci E2EE kontak | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + tombol tutup `IconButton` ber-tooltip. |
| `lib/features/chat/screens/chat_screen.dart` | 2850 | Banner perubahan kunci E2EE grup | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + tombol tutup `IconButton` ber-tooltip. |
| `lib/features/chat/screens/create_group_details_screen.dart` | 148 | Pilih foto grup baru | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/chat/screens/create_group_select_members_screen.dart` | 153 | Hapus chip anggota terpilih | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/chat/screens/group_details_screen.dart` | 1003 | Ubah foto grup (admin) | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/chat/screens/group_details_screen.dart` | 1604 | Chip filter tab media grup | Fokusabel Interaktif | `Semantics(button: true, selected: ...)` + `MekaarFocusable`. |
| `lib/features/chat/screens/group_details_screen.dart` | 1699 | Buka item galeri foto/video grup | Fokusabel Interaktif | `Semantics(button: file != null)` + `MekaarFocusable(enabled: file != null)`. |
| `lib/features/chat/screens/incoming_call_screen.dart` | 806 | Geser ke atas Terima/Tolak panggilan masuk | Gestur Khusus Non-Tap + Alternatif | `Semantics(button: true, onTap: ...)` mengeksekusi Terima/Tolak langsung via pembaca layar tanpa perlu geser. |
| `lib/features/chat/screens/main_navigation_screen.dart` | 308 | Tombol `Hentikan` pada banner hangout | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + hit target >= 48dp. |
| `lib/features/chat/screens/unified_camera_screen.dart` | 464 | `onTapUp` tentukan titik fokus pratinjau kamera | Gestur Khusus Non-Tap + Alternatif | Gestur ketuk koordinat spasial viewfinder kamera; tombol Shutter & Flash memakai kontrol fokusabel tersendiri. |
| `lib/features/chat/screens/unified_camera_screen.dart` | 591 | Shutter kamera (tap foto / tahan video) | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` (`Enter`/`Space` foto atau henti rekam). |
| `lib/features/chat/widgets/call_history_bubble.dart` | 163 | Ketuk riwayat panggilan untuk panggil balik / pilih | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + `Tooltip`. |
| `lib/features/chat/widgets/chat_composer.dart` | 1234 | Pilih paket tab emoji/stiker | Fokusabel Interaktif | `Semantics(button: true, selected: ..., onTap: ...)` + `MekaarFocusable` + hit target >= 48dp. |
| `lib/features/chat/widgets/chat_composer.dart` | 1390 | Sisipkan emoji terbaru | Fokusabel Interaktif | `Semantics(button: true, onTap: ...)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/features/chat/widgets/chat_composer.dart` | 1455 | Sisipkan emoji standar | Fokusabel Interaktif | `Semantics(button: true, onTap: ...)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/features/chat/widgets/chat_composer.dart` | 1552 | Sisipkan stiker/custom emoji | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/chat/widgets/chat_composer.dart` | 1956 | Geser horizontal untuk membatalkan rekaman suara | Gestur Khusus Non-Tap + Alternatif | Tersedia tombol `IconButton(key: 'voice_discard_btn', tooltip: 'Batal Rekam')` tepat di sebelah kiri baris rekaman. |
| `lib/features/chat/widgets/chat_composer.dart` | 2405 | Sakelar mode cepat Mikrofon / Kamera | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/chat/widgets/chat_composer.dart` | 2472 | Geser vertikal pada tombol aksi utama untuk ubah mode | Gestur Khusus Non-Tap + Alternatif | Aksi klik utama memakai `PressableScale` (`MekaarFocusable`) dan sakelar mode punya tombol fokusabel khusus di atasnya. |
| `lib/features/chat/widgets/chat_composer.dart` | 2714 | Geser ke bawah untuk batalkan pratinjau balasan | Gestur Khusus Non-Tap + Alternatif | Didampingi tombol tutup `IconButton` ber-tooltip di ujung kanan banner balasan. |
| `lib/features/chat/widgets/chat_swipe_action_wrapper.dart` | 105 | Geser ke kanan untuk membalas pesan | Gestur Khusus Non-Tap + Alternatif | Tersedia `CustomSemanticsAction(label: 'Balas')` serta opsi Balas pada menu konteks fokusabel gelembung. |
| `lib/features/chat/widgets/document_send_preview_sheet.dart` | 641 | Tombol kirim dokumen dari lembar pratinjau | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/chat/widgets/image_send_preview_sheet.dart` | 240 | Pilih thumbnail foto pratinjau | Fokusabel Interaktif | `Semantics(button: true, selected: ...)` + `MekaarFocusable`. |
| `lib/features/chat/widgets/image_send_preview_sheet.dart` | 275 | Hapus item foto dari daftar kirim | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/chat/widgets/image_send_preview_sheet.dart` | 385 | Toggle kirim Foto Sekali Lihat `(1)` | Fokusabel Interaktif | `Semantics(button: true, selected: ...)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/features/chat/widgets/image_send_preview_sheet.dart` | 469 | Tombol kirim foto/album dari lembar pratinjau | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/features/chat/widgets/nearby_orbital_canvas.dart` | 225 | Gelembung avatar peer radar nearby (pan + tap) | Fokusabel Interaktif | `Semantics(button: item.onTap != null)` + `MekaarFocusable` untuk aktivasi keyboard; pegas pan bersifat visual. |
| `lib/features/map/screens/location_picker_screen.dart` | 465 | Tombol `Hapus riwayat` pencarian lokasi | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + `errorTextOf` + hit target >= 48dp. |
| `lib/features/settings/screens/add_trip_screen.dart` | 357 | Tombol `Hapus riwayat` pencarian tujuan perjalanan | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + `errorTextOf` + hit target >= 48dp. |
| `lib/features/settings/screens/chat_theme_settings_screen.dart` | 1174 | Pilih warna utama gelembung | Fokusabel Interaktif | `Semantics(button: true, selected: ...)` + `MekaarFocusable`. |
| `lib/features/settings/screens/chat_theme_settings_screen.dart` | 1253 | Pilih warna akhir gradasi gelembung | Fokusabel Interaktif | `Semantics(button: true, selected: ...)` + `MekaarFocusable`. |
| `lib/features/settings/screens/duress_pin_screen.dart` | 238 | Tombol papan ketik angka/Batal/Hapus PIN darurat | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/settings/screens/profile_screen.dart` | 507 | Buka pratinjau avatar profil penuh | Fokusabel Interaktif | `Semantics(button: ...)` + `MekaarFocusable`. |
| `lib/features/settings/widgets/sound_preference_section.dart` | 212 | Putar/henti pratinjau nada notifikasi | Fokusabel Interaktif | `Semantics(button: enabled)` + `MekaarFocusable` + hit target >= 48x48dp. |
| `lib/features/sos/screens/sos_active_screen.dart` | 366 | Ketuk chip aksi/status pada layar SOS aktif | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable`. |
| `lib/features/sos/screens/video_emergency_screen.dart` | 332 | Ketuk dua kali membuka kunci layar darurat terselubung | Gestur Khusus Non-Tap + Alternatif | Penguncian layar tak disengaja (*pocket-lock*); ketuk ganda menghindari sentuhan saku dan dilengkapi `Semantics(button: true, onTap: _toggleScreenLock)` untuk TalkBack. |
| `lib/features/sos/screens/video_emergency_screen.dart` | 526 | Tombol aksi layar video darurat (kamera/henti/dsb.) | Fokusabel Interaktif | `Semantics(button: true)` + `MekaarFocusable` + `MekaarColors.sosDeep`. |
