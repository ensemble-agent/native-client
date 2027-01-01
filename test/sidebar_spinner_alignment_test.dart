import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  Widget buildSidebar({
    required bool isMobileDrawer,
    required Conversation conv,
    bool sharingEnabled = true,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return MaterialApp(
      theme: buildEnsembleTheme(dark: true),
      home: Scaffold(
        body: SizedBox(
          width: isMobileDrawer ? 280 : 260,
          height: 700,
          child: EnsembleSidebar(
            user: UserPublic(
              id: 'u1',
              username: 'tester',
              email: 'tester@example.com',
              role: 'user',
              createdAt: now,
            ),
            models: const [
              UserModelOption(
                id: 'm1',
                displayName: 'Claude',
                iconKey: ModelIconKey.claude,
              ),
            ],
            conversations: [conv],
            activeConversationId: '',
            darkMode: true,
            draftsByConversation: const {},
            newChatDraft: '',
            sidebarWidth: 260,
            isMobileDrawer: isMobileDrawer,
            sharingEnabled: sharingEnabled,
            onShareConversation: sharingEnabled ? (_) {} : null,
            onResizeWidth: (_) {},
            onSelectConversation: (_) {},
            onNewChat: () {},
            onDeleteConversation: (_) {},
            onTogglePin: (_) {},
            onToggleTheme: () {},
            onOpenSettings: () {},
            onLogout: () {},
            onClose: () {},
          ),
        ),
      ),
    );
  }

  testWidgets('mobile running spinner sits flush beside uniform action buttons',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final conv = Conversation(
      id: 'c1',
      userId: 'u1',
      title: 'A very long conversation title that truncates cleanly',
      modelEntryId: 'm1',
      permissionPolicy: PermissionPolicy.ask,
      containerStatus: 'idle',
      pinned: false,
      isRunning: true,
      createdAt: now,
      updatedAt: now,
    );

    await tester.pumpWidget(buildSidebar(isMobileDrawer: true, conv: conv));
    await tester.pump();

    final spinnerRect = tester.getRect(find.byType(CircularProgressIndicator));
    final pinIconRect = tester.getRect(find.byIcon(LucideIcons.pin));
    final shareIconRect = tester.getRect(find.byIcon(LucideIcons.share2));
    final trashIconRect = tester.getRect(find.byIcon(LucideIcons.trash2));

    // Because Container(24x24) passes tight constraints to Icon, pinIconRect
    // is the 24x24 visual box (2px inside the 28x28 button). The painted 13.5px
    // glyph sits centered inside it, so the visual gap is 7.25px (was 10.25px).
    expect(pinIconRect.left - spinnerRect.right, closeTo(2.0, 0.5));
    final visualGapToPinGlyph =
        (pinIconRect.center.dx - 13.5 / 2) - spinnerRect.right;
    expect(visualGapToPinGlyph, closeTo(7.25, 0.5));

    // Vertically centered with action icons.
    expect(spinnerRect.center.dy, closeTo(pinIconRect.center.dy, 0.5));
    expect(spinnerRect.center.dy, closeTo(trashIconRect.center.dy, 0.5));

    // Uniform spacing between Pin, Share, and Trash centers (28px each).
    expect(shareIconRect.center.dx - pinIconRect.center.dx, closeTo(28.0, 0.5));
    expect(trashIconRect.center.dx - shareIconRect.center.dx, closeTo(28.0, 0.5));
  });

  testWidgets('inactive desktop running spinner stays aligned right',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final conv = Conversation(
      id: 'c1',
      userId: 'u1',
      title: 'Working chat',
      modelEntryId: 'm1',
      permissionPolicy: PermissionPolicy.ask,
      containerStatus: 'idle',
      pinned: false,
      isRunning: true,
      createdAt: now,
      updatedAt: now,
    );

    await tester.pumpWidget(buildSidebar(isMobileDrawer: false, conv: conv));
    await tester.pump();

    final spinnerRect = tester.getRect(find.byType(CircularProgressIndicator));
    final sidebarRect = tester.getRect(find.byType(EnsembleSidebar));
    // ListView horizontal padding (8) + Row horizontal padding (10) + 1px border.
    expect(sidebarRect.right - spinnerRect.right, closeTo(19.0, 1.5));
  });
}
