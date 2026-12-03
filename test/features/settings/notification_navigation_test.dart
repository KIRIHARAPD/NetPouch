import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/ports/notification_host.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';

import '../../app/app_bootstrap_test.dart' show finish;
import '../../app/transfer_notifications_test.dart';
import '../../core/transfer/transfer_history_repository_test.dart';
import 'transfer_history_view_model_test.dart' show historyRow;

void main() {
  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 通知点击切到设置并展开正确历史页，开关默认关闭且可保存', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final h = NoticeHarness();
      await h.open(
        enabled: false,
        initial: [
          for (var i = 1; i <= 15; i++)
            TransferRecord.fromJson({
              ...historyRow(i).toJson(),
              'startedAt': DateTime.utc(2030, 1, i).toIso8601String(),
            }),
        ],
      );
      final terminal = TerminalIdentityRepository(
        identity: const TerminalIdentity(terminalId: clientId, name: '本机'),
      );
      final shared = SharedFilesRepository();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: AppShell(
              terminalRepository: terminal,
              sharedFilesRepository: shared,
              history: h.history,
              notifications: h.notices,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        final toggle = find.byType(Switch);
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(toggle).value, false);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(h.store.value, true);
        await tester.tap(find.text('文件共享'));
        await tester.pumpAndSettle();
        final saved = historyStart(h.history, activity: TransferActivity.save)!
          ..finish(TransferResult.saved);
        await tester.pumpAndSettle();
        h.host.bus.add(NoticeEvent(saved.record.id, clicked: true));
        await tester.pumpAndSettle();
        expect(find.text('第 2 / 2 页'), findsOneWidget);
        expect(find.text(saved.record.id), findsOneWidget);
        final row = find.text('本机保存 · 本机文件已保存');
        expect(row, findsOneWidget);
        expect(tester.getCenter(row).dy, inInclusiveRange(0, 900));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await h.close(tester);
        await finish(tester, terminal.close());
        await finish(tester, shared.close());
      }
    });
  }
  testWidgets('通知对应历史已清理时明确提示，不按同名文件跳到另一个任务', (tester) async {
    final h = NoticeHarness();
    await h.open();
    final terminal = TerminalIdentityRepository(
      identity: const TerminalIdentity(terminalId: clientId, name: '本机'),
    );
    final shared = SharedFilesRepository();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AppShell(
            terminalRepository: terminal,
            sharedFilesRepository: shared,
            history: h.history,
            notifications: h.notices,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final saved = historyStart(h.history, activity: TransferActivity.save)!
        ..finish(TransferResult.saved);
      await tester.pumpAndSettle();
      await finish(tester, h.history.removeFinished({saved.record.id}));
      h.host.bus.add(NoticeEvent(saved.record.id, clicked: true));
      await tester.pumpAndSettle();
      expect(find.text('该传输记录已清理'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await h.close(tester);
      await finish(tester, terminal.close());
      await finish(tester, shared.close());
    }
  });
}
