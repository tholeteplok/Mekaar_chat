import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mekaar_chat/core/constants/icons.dart';
import 'package:mekaar_chat/core/navigation/app_navigator.dart';
import 'package:mekaar_chat/core/routes/app_routes.dart';
import 'package:mekaar_chat/features/chat/providers/call_state_provider.dart';
import 'package:mekaar_chat/features/chat/screens/call_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    AppNavigator.currentRouteName = null;
  });

  group('ActiveCallOverlayController & PiP Position Helper', () {
    test('startSession, minimize, maximize, dan endSession bekerja konsisten', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final controller = container.read(activeCallOverlayProvider.notifier);
      expect(container.read(activeCallOverlayProvider).hasActiveSession, isFalse);

      const session = ActiveCallSession(
        callId: 'call-1',
        roomId: 'room-1',
        chatName: 'Budi',
        callerId: 'u1',
        receiverId: 'u2',
        isCaller: true,
        callType: 'video',
        sessionKey: 's1',
      );

      controller.startSession(session);
      var state = container.read(activeCallOverlayProvider);
      expect(state.hasActiveSession, isTrue);
      expect(state.isMinimized, isFalse);
      expect(state.session?.sessionKey, 's1');

      controller.minimize();
      state = container.read(activeCallOverlayProvider);
      expect(state.isMinimized, isTrue);

      // Re-trigger sesi yang sama saat minimized langsung maximize tanpa reset sessionKey
      controller.startSession(
        const ActiveCallSession(
          callId: 'call-1',
          roomId: 'room-1',
          chatName: 'Budi',
          callerId: 'u1',
          receiverId: 'u2',
          isCaller: true,
          callType: 'video',
          sessionKey: 's2-ignored',
        ),
      );
      state = container.read(activeCallOverlayProvider);
      expect(state.isMinimized, isFalse);
      expect(state.session?.sessionKey, 's1');

      controller.minimize();
      controller.maximize();
      expect(container.read(activeCallOverlayProvider).isMinimized, isFalse);

      controller.endSession();
      state = container.read(activeCallOverlayProvider);
      expect(state.hasActiveSession, isFalse);
      expect(state.isMinimized, isFalse);
    });

    test('clampAndSnapPipOffset menjepit SafeArea Y dan menempel ke tepi kiri/kanan terdekat', () {
      const screen = Size(400, 800);
      const padding = EdgeInsets.only(top: 40, bottom: 24);
      const pipSize = Size(124, 176);

      // Dekat tepi kiri & melebihi batas atas
      final topLeft = clampAndSnapPipOffset(
        offset: const Offset(40, -10),
        screenSize: screen,
        padding: padding,
        pipSize: pipSize,
      );
      expect(topLeft.dx, 12);
      expect(topLeft.dy, 52); // 40 + 12

      // Dekat tepi kanan & melebihi batas bawah
      final bottomRight = clampAndSnapPipOffset(
        offset: const Offset(250, 750),
        screenSize: screen,
        padding: padding,
        pipSize: pipSize,
      );
      expect(bottomRight.dx, 400 - 124 - 12);
      expect(bottomRight.dy, 800 - 24 - 176 - 12);
    });
  });

  group('CallFloatingPipView & Privacy Guard Widget Tests', () {
    testWidgets('Kartu PiP video dapat diketuk untuk maximize, akhiri panggilan, dan tidak memblokir layar di belakang', (tester) async {
      var maximized = 0;
      var hungUp = 0;
      var chatTapped = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: ElevatedButton(
                    onPressed: () => chatTapped++,
                    child: const Text('Kirim Pesan Chat'),
                  ),
                ),
                CallFloatingPipView(
                  isVideoCall: true,
                  chatName: 'Siti',
                  statusText: '01:24',
                  onMaximize: () => maximized++,
                  onHangup: () => hungUp++,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('01:24'), findsOneWidget);

      // Area di belakang overlay tetap dapat disentuh (hit-test pass-through)
      await tester.tap(find.text('Kirim Pesan Chat'));
      await tester.pump();
      expect(chatTapped, 1);

      // Ketuk tombol akhiri panggilan di PiP
      await tester.tap(find.byIcon(MekaarIcons.callEnd));
      await tester.pump();
      expect(hungUp, 1);

      // Ketuk kartu PiP untuk maximize
      await tester.tap(find.text('01:24'));
      await tester.pump();
      expect(maximized, 1);
    });

    testWidgets('Pil PiP panggilan suara menampilkan nama & status, dan CallScreen bersembunyi saat PIN screen aktif', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CallFloatingPipView(
              isVideoCall: false,
              chatName: 'Guardian',
              statusText: '00:45',
              onMaximize: () {},
              onHangup: () {},
            ),
          ),
        ),
      );

      expect(find.text('Guardian'), findsOneWidget);
      expect(find.text('00:45'), findsOneWidget);

      // Saat hideMiniOverlay atau AppRoutes.pin aktif, CallScreen mode minimized tidak merender PiP
      AppNavigator.currentRouteName = AppRoutes.pin;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: CallScreen(
              roomId: 'room-pin',
              chatName: 'Rahasia',
              callerId: 'u1',
              receiverId: 'u2',
              isCaller: true,
              callType: 'video',
              isMinimized: true,
              hideMiniOverlay: true,
              onMinimize: () {},
              onMaximize: () {},
              onCallClosed: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.bySemanticsLabel('Panggilan video diminimalkan, ketuk untuk memperbesar'),
        findsNothing,
      );
    });
  });
}
