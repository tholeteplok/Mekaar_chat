import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/core/constants/icons.dart';
import 'package:mekaar_chat/core/widgets/call_audio_output_sheet.dart';
import 'package:mekaar_chat/features/chat/utils/call_audio_output_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('T2 — resolveInitialAudioOutput (Pure Function)', () {
    test('Memilih bluetooth lebih dulu jika tersedia pada panggilan suara maupun video', () {
      const devices = ['earpiece', 'speaker', 'wired-headset', 'bluetooth'];
      expect(
        resolveInitialAudioOutput(availableKinds: devices, isVideoCall: false),
        audioOutputBluetooth,
      );
      expect(
        resolveInitialAudioOutput(availableKinds: devices, isVideoCall: true),
        audioOutputBluetooth,
      );
    });

    test('Memilih wired-headset bila tidak ada bluetooth', () {
      const devices = ['earpiece', 'speaker', 'wired-headset'];
      expect(
        resolveInitialAudioOutput(availableKinds: devices, isVideoCall: false),
        audioOutputWiredHeadset,
      );
      expect(
        resolveInitialAudioOutput(availableKinds: devices, isVideoCall: true),
        audioOutputWiredHeadset,
      );
    });

    test('Jatuh ke speaker (video) dan earpiece (suara) bila hanya perangkat bawaan', () {
      const builtinOnly = ['earpiece', 'speaker'];
      expect(
        resolveInitialAudioOutput(availableKinds: builtinOnly, isVideoCall: true),
        audioOutputSpeaker,
      );
      expect(
        resolveInitialAudioOutput(availableKinds: builtinOnly, isVideoCall: false),
        audioOutputEarpiece,
      );
    });

    test('Daftar kosong (kegagalan enumerasi) tetap aman jatuh ke default', () {
      expect(
        resolveInitialAudioOutput(availableKinds: const [], isVideoCall: true),
        audioOutputSpeaker,
      );
      expect(
        resolveInitialAudioOutput(availableKinds: const [], isVideoCall: false),
        audioOutputEarpiece,
      );
    });
  });

  group('T4 — resolveNextAudioOutputOnDeviceChange', () {
    test('Mengaktifkan bluetooth yang telat ditemukan dalam jendela startup grace', () {
      expect(
        resolveNextAudioOutputOnDeviceChange(
          currentKind: audioOutputEarpiece,
          availableKinds: const ['earpiece', 'speaker', 'bluetooth'],
          isVideoCall: false,
          userManuallySelected: false,
          withinStartupGraceWindow: true,
        ),
        audioOutputBluetooth,
      );
    });

    test('Tidak merebut rute saat bluetooth disambungkan di tengah panggilan setelah grace', () {
      expect(
        resolveNextAudioOutputOnDeviceChange(
          currentKind: audioOutputSpeaker,
          availableKinds: const ['earpiece', 'speaker', 'bluetooth'],
          isVideoCall: true,
          userManuallySelected: false,
          withinStartupGraceWindow: false,
        ),
        isNull,
      );
    });

    test('Tidak merebut rute jika pengguna sudah memilih manual meski masih di grace', () {
      expect(
        resolveNextAudioOutputOnDeviceChange(
          currentKind: audioOutputSpeaker,
          availableKinds: const ['earpiece', 'speaker', 'bluetooth'],
          isVideoCall: false,
          userManuallySelected: true,
          withinStartupGraceWindow: true,
        ),
        isNull,
      );
    });

    test('Fallback otomatis saat rute aktif (bluetooth) dicabut di tengah panggilan', () {
      expect(
        resolveNextAudioOutputOnDeviceChange(
          currentKind: audioOutputBluetooth,
          availableKinds: const ['earpiece', 'speaker'],
          isVideoCall: false,
          userManuallySelected: true,
          withinStartupGraceWindow: false,
        ),
        audioOutputEarpiece,
      );

      expect(
        resolveNextAudioOutputOnDeviceChange(
          currentKind: audioOutputBluetooth,
          availableKinds: const ['earpiece', 'speaker', 'wired-headset'],
          isVideoCall: true,
          userManuallySelected: true,
          withinStartupGraceWindow: false,
        ),
        audioOutputWiredHeadset,
      );
    });
  });

  group('T3 — Helper Model & Picker Condition', () {
    test('Normalisasi label fallback dan label tombol ringkas', () {
      final rawBt = CallAudioOutputDevice.fromRaw(deviceId: 'bluetooth', label: '');
      expect(rawBt.label, 'Bluetooth');
      expect(shortAudioOutputButtonLabel(audioOutputBluetooth), 'Bluetooth');
      expect(shortAudioOutputButtonLabel(audioOutputWiredHeadset), 'Headset');
      expect(shortAudioOutputButtonLabel(audioOutputSpeaker), 'Speaker');
      expect(shortAudioOutputButtonLabel(audioOutputEarpiece), 'Earpiece');
    });

    test('shouldOpenAudioOutputPicker hanya membuka sheet bila ada headset atau butuh izin', () {
      final builtin = [
        CallAudioOutputDevice.fromRaw(deviceId: 'speaker', label: 'Speaker'),
        CallAudioOutputDevice.fromRaw(deviceId: 'earpiece', label: 'Earpiece'),
      ];
      expect(
        shouldOpenAudioOutputPicker(builtin, showBluetoothPermissionPrompt: false),
        isFalse,
      );
      expect(
        shouldOpenAudioOutputPicker(builtin, showBluetoothPermissionPrompt: true),
        isTrue,
      );

      final withBt = [
        ...builtin,
        CallAudioOutputDevice.fromRaw(deviceId: 'bluetooth', label: 'Galaxy Buds2'),
      ];
      expect(
        shouldOpenAudioOutputPicker(withBt, showBluetoothPermissionPrompt: false),
        isTrue,
      );
    });
  });

  group('T3 — Widget Test CallAudioOutputSheet', () {
    testWidgets('Menampilkan nama earphone Bluetooth, centang rute aktif, dan opsi izin', (tester) async {
      CallAudioOutputSelectionResult? picked;
      final devices = [
        CallAudioOutputDevice.fromRaw(deviceId: 'bluetooth', label: 'Sony WF-1000XM5'),
        CallAudioOutputDevice.fromRaw(deviceId: 'speaker', label: 'Speaker'),
        CallAudioOutputDevice.fromRaw(deviceId: 'earpiece', label: 'Earpiece'),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    picked = await CallAudioOutputSheet.show(
                      context: context,
                      devices: devices,
                      activeKind: audioOutputSpeaker,
                      showBluetoothPermissionPrompt: true,
                    );
                  },
                  child: const Text('Buka Pemilih'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Buka Pemilih'));
      await tester.pumpAndSettle();

      expect(find.text('Output Audio'), findsOneWidget);
      expect(find.text('Sony WF-1000XM5'), findsOneWidget);
      expect(find.text('Speaker'), findsOneWidget);
      expect(find.text('Earpiece'), findsOneWidget);
      expect(find.text('Ketuk untuk mengizinkan akses perangkat di sekitar'), findsOneWidget);
      expect(find.byIcon(MekaarIcons.checkCircle), findsOneWidget);

      await tester.tap(find.text('Sony WF-1000XM5'));
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      expect(picked!.requestBluetoothPermission, isFalse);
      expect(picked!.selectedDevice?.kind, audioOutputBluetooth);
      expect(picked!.selectedDevice?.label, 'Sony WF-1000XM5');
    });

    testWidgets('Mengetuk baris izin Bluetooth mengembalikan requestBluetoothPermission == true', (tester) async {
      CallAudioOutputSelectionResult? picked;
      final devices = [
        CallAudioOutputDevice.fromRaw(deviceId: 'speaker', label: 'Speaker'),
        CallAudioOutputDevice.fromRaw(deviceId: 'earpiece', label: 'Earpiece'),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () async {
                    picked = await CallAudioOutputSheet.show(
                      context: context,
                      devices: devices,
                      activeKind: audioOutputEarpiece,
                      showBluetoothPermissionPrompt: true,
                    );
                  },
                  child: const Text('Buka Pemilih'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Buka Pemilih'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ketuk untuk mengizinkan akses perangkat di sekitar'));
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      expect(picked!.requestBluetoothPermission, isTrue);
      expect(picked!.selectedDevice, isNull);
    });
  });
}
