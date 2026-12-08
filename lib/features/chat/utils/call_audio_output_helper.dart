import 'package:flutter/widgets.dart';

import '../../../core/constants/icons.dart';

/// Jenis output audio resmi yang dikenali oleh `flutter_webrtc` AudioSwitch (Android).
const String audioOutputBluetooth = 'bluetooth';
const String audioOutputWiredHeadset = 'wired-headset';
const String audioOutputSpeaker = 'speaker';
const String audioOutputEarpiece = 'earpiece';

/// Representasi perangkat output audio panggilan.
class CallAudioOutputDevice {
  final String deviceId;
  final String label;
  final String kind;

  const CallAudioOutputDevice({
    required this.deviceId,
    required this.label,
    required this.kind,
  });

  factory CallAudioOutputDevice.fromRaw({
    required String deviceId,
    required String label,
  }) {
    final normalizedKind = normalizeAudioOutputKind(deviceId);
    final cleanedLabel = label.trim();
    return CallAudioOutputDevice(
      deviceId: deviceId.trim().isNotEmpty ? deviceId.trim() : normalizedKind,
      label: cleanedLabel.isNotEmpty
          ? cleanedLabel
          : defaultAudioOutputLabel(normalizedKind),
      kind: normalizedKind,
    );
  }
}

/// Menormalkan `deviceId` / `kind` perangkat output audio ke salah satu dari 4 jenis kanonik.
String normalizeAudioOutputKind(String raw) {
  final lower = raw.trim().toLowerCase();
  if (lower == audioOutputBluetooth || lower.contains('bluetooth')) {
    return audioOutputBluetooth;
  }
  if (lower == audioOutputWiredHeadset ||
      lower.contains('wired') ||
      lower.contains('headset')) {
    return audioOutputWiredHeadset;
  }
  if (lower == audioOutputSpeaker || lower.contains('speaker')) {
    return audioOutputSpeaker;
  }
  if (lower == audioOutputEarpiece || lower.contains('earpiece')) {
    return audioOutputEarpiece;
  }
  return lower.isEmpty ? audioOutputEarpiece : lower;
}

/// Label tampilan default bahasa Indonesia untuk jenis output audio.
String defaultAudioOutputLabel(String kind) {
  switch (normalizeAudioOutputKind(kind)) {
    case audioOutputBluetooth:
      return 'Bluetooth';
    case audioOutputWiredHeadset:
      return 'Headset Kabel';
    case audioOutputSpeaker:
      return 'Speaker';
    case audioOutputEarpiece:
    default:
      return 'Earpiece';
  }
}

/// Label ringkas tombol kontrol agar tidak overflow di baris 4 tombol CallScreen.
String shortAudioOutputButtonLabel(String kind) {
  switch (normalizeAudioOutputKind(kind)) {
    case audioOutputBluetooth:
      return 'Bluetooth';
    case audioOutputWiredHeadset:
      return 'Headset';
    case audioOutputSpeaker:
      return 'Speaker';
    case audioOutputEarpiece:
    default:
      return 'Earpiece';
  }
}

/// Satu sumber kebenaran ikon perangkat rute output audio panggilan (T3, gaya Bold).
IconData audioOutputIconForKind(String kind) {
  switch (normalizeAudioOutputKind(kind)) {
    case audioOutputBluetooth:
      return MekaarIcons.audioBluetooth;
    case audioOutputWiredHeadset:
      return MekaarIcons.audioWiredHeadset;
    case audioOutputSpeaker:
      return MekaarIcons.audioSpeaker;
    case audioOutputEarpiece:
    default:
      return MekaarIcons.audioEarpiece;
  }
}

/// Menentukan rute output audio awal saat panggilan disiapkan:
/// 1. `'bluetooth'` bila tersedia
/// 2. `'wired-headset'` bila tersedia
/// 3. Fallback bawaan: `'speaker'` untuk video call, `'earpiece'` untuk panggilan suara
String resolveInitialAudioOutput({
  required List<String> availableKinds,
  required bool isVideoCall,
}) {
  final normalized = availableKinds.map(normalizeAudioOutputKind).toSet();
  if (normalized.contains(audioOutputBluetooth)) {
    return audioOutputBluetooth;
  }
  if (normalized.contains(audioOutputWiredHeadset)) {
    return audioOutputWiredHeadset;
  }
  return isVideoCall ? audioOutputSpeaker : audioOutputEarpiece;
}

/// Menentukan perubahan rute saat sistem memancarkan `onDeviceChange` di tengah panggilan:
/// - Selama jendela grace awal & user belum memilih rute manual: jika headset muncul terlambat
///   akibat discovery asinkron `AudioSwitch`, aktifkan headset tersebut.
/// - Jika rute aktif sekarang menghilang/dicabut: jatuhkan ke rute terbaik via [resolveInitialAudioOutput].
/// - Jika user menyambungkan headset baru di tengah panggilan (setelah grace / sudah pilih manual):
///   kembalikan `null` agar rute manual pengguna tidak direbut secara otomatis (T4).
String? resolveNextAudioOutputOnDeviceChange({
  required String currentKind,
  required List<String> availableKinds,
  required bool isVideoCall,
  required bool userManuallySelected,
  required bool withinStartupGraceWindow,
}) {
  if (availableKinds.isEmpty) return null;

  final normalizedCurrent = normalizeAudioOutputKind(currentKind);
  final normalizedAvailable = availableKinds.map(normalizeAudioOutputKind).toSet();

  // 1. Rute yang sedang aktif menghilang/terputus -> pindah ke fallback yang tersedia
  if (!normalizedAvailable.contains(normalizedCurrent)) {
    return resolveInitialAudioOutput(
      availableKinds: availableKinds,
      isVideoCall: isVideoCall,
    );
  }

  // 2. Startup grace window (Bluetooth discovery async di AudioSwitch)
  if (withinStartupGraceWindow &&
      !userManuallySelected &&
      (normalizedCurrent == audioOutputSpeaker ||
          normalizedCurrent == audioOutputEarpiece)) {
    if (normalizedAvailable.contains(audioOutputBluetooth)) {
      return audioOutputBluetooth;
    }
    if (normalizedAvailable.contains(audioOutputWiredHeadset)) {
      return audioOutputWiredHeadset;
    }
  }

  // 3. Hormati pilihan rute saat ini (termasuk headset baru yang disambungkan di tengah panggilan)
  return null;
}

/// Mengembalikan `true` bila pemilih sheet multi-perangkat perlu dibuka saat tombol diketuk.
/// Jika hanya tersedia speaker+earpiece dan tidak ada ajakan izin Bluetooth -> putar langsung.
bool shouldOpenAudioOutputPicker(
  List<CallAudioOutputDevice> devices, {
  required bool showBluetoothPermissionPrompt,
}) {
  if (showBluetoothPermissionPrompt) return true;
  for (final device in devices) {
    final kind = normalizeAudioOutputKind(device.kind);
    if (kind == audioOutputBluetooth || kind == audioOutputWiredHeadset) {
      return true;
    }
  }
  return devices.length > 2;
}
