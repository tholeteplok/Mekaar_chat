import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mekaar_chat/core/providers/time_tick_provider.dart';
import 'package:mekaar_chat/core/widgets/bubbles/read_receipt_icon.dart';
import 'package:mekaar_chat/core/widgets/chat_bubble.dart';
import 'package:mekaar_chat/core/widgets/scroll_to_bottom_button.dart';
import 'package:mekaar_chat/data/models/chat_theme_model.dart';
import 'package:mekaar_chat/data/models/message_model.dart';
import 'package:mekaar_chat/data/repositories/forwarding_protection_repository.dart';
import 'package:mekaar_chat/data/repositories/screen_protection_repository.dart';
import 'package:mekaar_chat/data/services/media_upload_service.dart';
import 'package:mekaar_chat/features/chat/providers/chat_provider.dart';
import 'package:mekaar_chat/features/chat/providers/forwarding_protection_provider.dart';
import 'package:mekaar_chat/features/chat/providers/screen_protection_provider.dart';
import 'package:mekaar_chat/features/chat/utils/chat_jump.dart';
import 'package:mekaar_chat/features/chat/widgets/chat_message_list_view.dart';
import 'package:mekaar_chat/features/chat/widgets/chat_swipe_action_wrapper.dart';
import 'package:mekaar_chat/features/settings/providers/chat_theme_provider.dart';

class _FakeChatThemeNotifier extends ChatThemeNotifier {
  _FakeChatThemeNotifier() {
    state = const AsyncValue.data(ChatThemePreference());
  }
}

class _FakeChatActionsNotifier extends Fake implements ChatActionsNotifier {
  @override
  bool canEdit(Message message, {required bool isGuardianRoom}) => false;

  @override
  bool canForward(Message message, {bool forwardingProtectionActive = false}) =>
      true;
}

class _StaticActiveUploadsNotifier extends ActiveMediaUploadsNotifier {
  _StaticActiveUploadsNotifier(List<ActiveMediaUpload> initial) {
    state = initial;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('id_ID', null);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Batch 5 — Paket C (C1–C7)', () {
    testWidgets(
      'C1: ScrollToBottomButton keluar dari semantics saat visible=false dan menampilkan Tooltip saat visible=true',
      (tester) async {
        final handle = tester.ensureSemantics();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ScrollToBottomButton(
                visible: false,
                onTap: () {},
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.bySemanticsLabel('Ke pesan terbaru'), findsNothing);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ScrollToBottomButton(
                visible: true,
                onTap: () {},
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.bySemanticsLabel('Ke pesan terbaru'), findsOneWidget);
        expect(find.byType(Tooltip), findsOneWidget);

        handle.dispose();
      },
    );

    testWidgets(
      'C2: ReadReceiptIcon memaparkan label semantik tepat untuk keempat status',
      (tester) async {
        final handle = tester.ensureSemantics();

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ReadReceiptIcon(
                    status: ReadReceiptStatus.pending,
                    color: Colors.grey,
                  ),
                  ReadReceiptIcon(
                    status: ReadReceiptStatus.sent,
                    color: Colors.grey,
                  ),
                  ReadReceiptIcon(
                    status: ReadReceiptStatus.delivered,
                    color: Colors.grey,
                  ),
                  ReadReceiptIcon(
                    status: ReadReceiptStatus.read,
                    color: Colors.green,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.bySemanticsLabel('menunggu terkirim'), findsOneWidget);
        expect(find.bySemanticsLabel('terkirim'), findsOneWidget);
        expect(find.bySemanticsLabel('tersampaikan'), findsOneWidget);
        expect(find.bySemanticsLabel('dibaca'), findsOneWidget);

        handle.dispose();
      },
    );

    test(
      'C3: TypingUsersNotifier menyimpan beberapa pengetik bersamaan tanpa saling menimpa & pruning TTL mandiri',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final sub = container.listen(
          typingUsersProvider('room_c3'),
          (_, _) {},
        );
        addTearDown(sub.close);

        final notifier = container.read(typingUsersProvider('room_c3').notifier);
        final t0 = DateTime.parse('2026-12-06T10:00:00Z');
        final t2 = DateTime.parse('2026-12-06T10:00:02Z');

        notifier.handleIncomingTyping(
          senderId: 'u_salma',
          isTyping: true,
          nowUtc: t0,
        );
        notifier.handleIncomingTyping(
          senderId: 'u_budi',
          isTyping: true,
          nowUtc: t2,
        );

        expect(
          container.read(typingUsersProvider('room_c3')).keys,
          containsAll(<String>['u_salma', 'u_budi']),
        );
        expect(
          formatGroupTypingLabel(
            container.read(typingUsersProvider('room_c3')).keys,
            const {'u_salma': 'Salma', 'u_budi': 'Budi'},
          ),
          equals('Salma dan Budi sedang mengetik…'),
        );

        // Pada +7 detik dari t0, Salma kedaluwarsa (TTL 6 dtk), Budi masih aktif (+5 dtk)
        notifier.pruneExpired(
          nowUtc: DateTime.parse('2026-12-06T10:00:07Z'),
        );
        final remaining = container.read(typingUsersProvider('room_c3'));
        expect(remaining.containsKey('u_salma'), isFalse);
        expect(remaining.containsKey('u_budi'), isTrue);
        expect(
          formatGroupTypingLabel(
            remaining.keys,
            const {'u_salma': 'Salma', 'u_budi': 'Budi', 'u_citra': 'Citra'},
          ),
          equals('Budi sedang mengetik…'),
        );
        expect(
          formatGroupTypingLabel(
            const ['u_salma', 'u_budi', 'u_citra'],
            const {'u_salma': 'Salma', 'u_budi': 'Budi', 'u_citra': 'Citra'},
          ),
          equals('Beberapa orang sedang mengetik…'),
        );
      },
    );

    test(
      'C4 unit: MediaUploadCancelToken memanggil abort callback tepat 1x & ActiveMediaUploadsNotifier menambah/menghapus state',
      () {
        final token = MediaUploadCancelToken();
        var aborted = 0;
        token.registerAbort(() => aborted++);

        expect(token.isCancelled, isFalse);
        token.cancel();
        token.cancel();
        expect(token.isCancelled, isTrue);
        expect(aborted, equals(1));

        final uploadsNotifier = ActiveMediaUploadsNotifier();
        final upload = ActiveMediaUpload(
          tempId: 'temp_1',
          fileName: 'video_liburan.mp4',
          type: MessageType.video,
          cancelToken: token,
        );
        uploadsNotifier.addUpload(upload);
        expect(uploadsNotifier.state.length, equals(1));
        uploadsNotifier.removeUpload('temp_1');
        expect(uploadsNotifier.state, isEmpty);
      },
    );

    testWidgets(
      'C4, C5, C6 UI: Strip Batal upload, sheet detail penanggap reaksi (long-press), dan indikator jump "Menuju pesan…"',
      (tester) async {
        const roomId = 'room_c456';
        final ts = DateTime.parse('2026-12-06T10:30:00Z');
        final cancelToken = MediaUploadCancelToken();
        final activeUpload = ActiveMediaUpload(
          tempId: 'temp_vid_1',
          fileName: 'video_liburan.mp4',
          type: MessageType.video,
          cancelToken: cancelToken,
        );

        final msgWithReactions = Message(
          id: 'msg_react_1',
          roomId: roomId,
          senderId: 'user_other',
          content: 'Kabar baik hari ini!',
          type: MessageType.text,
          reactions: const {
            '❤️': <String>['user_me', 'u_salma'],
          },
          createdAt: ts,
          updatedAt: ts,
        );

        final scrollController = ScrollController();
        final showScrollButton = ValueNotifier<bool>(false);
        final newMessageCount = ValueNotifier<int>(0);
        final isJumping = ValueNotifier<bool>(true);
        addTearDown(() {
          scrollController.dispose();
          showScrollButton.dispose();
          newMessageCount.dispose();
          isJumping.dispose();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              chatActionsProvider.overrideWithValue(_FakeChatActionsNotifier()),
              chatMessagesProvider(roomId).overrideWith(
                (ref) => Stream.value([msgWithReactions]),
              ),
              chatCallsProvider(roomId).overrideWith(
                (ref) => Stream.value(const []),
              ),
              roomScreenProtectionProvider(roomId).overrideWith(
                (ref) => Stream.value(const RoomScreenProtection.failClosed()),
              ),
              roomForwardingProtectionProvider(roomId).overrideWith(
                (ref) =>
                    Stream.value(const RoomForwardingProtection.failClosed()),
              ),
              chatThemeProvider.overrideWith((ref) => _FakeChatThemeNotifier()),
              timeTickProvider.overrideWith(
                (ref) => Stream.value(DateTime.parse('2026-12-06T10:31:00Z')),
              ),
              activeMediaUploadsProvider(roomId).overrideWith(
                (ref) => _StaticActiveUploadsNotifier([activeUpload]),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: ChatMessageListView(
                  chatId: roomId,
                  isGroup: true,
                  isGuardian: false,
                  topAreaHeight: 56,
                  searchQuery: '',
                  scrollController: scrollController,
                  isJumpingListenable: isJumping,
                  hiddenCallIds: const {},
                  otherLastRead: null,
                  selectedMessageIds: const {},
                  selectedCallIds: const {},
                  reactionAnchorMessageId: null,
                  participantNames: const {'u_salma': 'Salma'},
                  currentUserId: 'user_me',
                  showScrollButton: showScrollButton,
                  newMessageCount: newMessageCount,
                  onScrollToBottom: () {},
                  onToggleMessageSelection: (_) {},
                  onMessageLongPress: (_) {},
                  onToggleCallSelection: (_) {},
                  onCallLongPress: (_) {},
                  onInitiateCall: (_) {},
                  onDeleteSingleCall: (_) {},
                  onDeleteMessage: (_) {},
                  onUnsendMessage: (_) {},
                  onReplyMessage: (_) {},
                  onForwardMessage: (_) {},
                  onReactToMessage: (msg, emoji) {},
                  onSaveToVault: (_) {},
                  getSenderDisplayName: (_) => 'Salma',
                ),
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.pump();

        // C6: indikator jump tampil
        expect(find.text('Menuju pesan…'), findsOneWidget);
        isJumping.value = false;
        await tester.pump();
        expect(find.text('Menuju pesan…'), findsNothing);

        // C4: strip unggahan tampil dengan tombol Batal
        expect(find.text('Mengunggah video_liburan.mp4'), findsOneWidget);
        await tester.tap(find.text('Batal'));
        await tester.pump();
        expect(cancelToken.isCancelled, isTrue);

        // C5: ketuk panjang chip reaksi membuka MekaarBottomSheet dengan daftar nama
        await tester.longPress(find.text('❤️ 2'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('Reaksi Pesan'), findsOneWidget);
        expect(find.text('Anda, Salma'), findsOneWidget);
      },
    );

    testWidgets(
      'C6 controller: jumpToKeyedItem memberi sinyal onJumpingChanged(true -> false) saat langkah multi-scroll berjalan',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);

        final missingKey = GlobalKey();
        final jumpingEvents = <bool>[];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView.builder(
                controller: controller,
                itemCount: 40,
                itemBuilder: (_, i) => SizedBox(
                  height: 60,
                  child: Text('Item $i'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        var completed = false;
        late bool ok;
        final jumpFuture = jumpToKeyedItem(
          context: tester.element(find.byType(ListView)),
          controller: controller,
          itemKey: missingKey,
          maxSteps: 2,
          onJumpingChanged: jumpingEvents.add,
        ).then((res) {
          ok = res;
          completed = true;
        });

        while (!completed) {
          await tester.pump(const Duration(milliseconds: 30));
        }
        await jumpFuture;

        expect(ok, isFalse);
        expect(jumpingEvents, equals(<bool>[true, false]));
      },
    );

    testWidgets(
      'C7: ChatSwipeActionWrapper memaparkan aksi kustom "Balas" di semantics tree & memicu onReply',
      (tester) async {
        final handle = tester.ensureSemantics();

        var replied = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ChatSwipeActionWrapper(
                onReply: () => replied = true,
                child: const Text('Bubble uji C7'),
              ),
            ),
          ),
        );
        await tester.pump();

        final node = tester.getSemantics(find.text('Bubble uji C7'));
        final customActionId = CustomSemanticsAction.getIdentifier(
          const CustomSemanticsAction(label: 'Balas'),
        );
        final data = node.getSemanticsData();
        expect(data.customSemanticsActionIds, contains(customActionId));

        final semanticsOwner = tester
            .renderObject(find.byType(ChatSwipeActionWrapper))
            .owner!
            .semanticsOwner!;
        semanticsOwner.performAction(
          node.id,
          SemanticsAction.customAction,
          customActionId,
        );
        await tester.pump();
        expect(replied, isTrue);

        handle.dispose();
      },
    );
  });
}
