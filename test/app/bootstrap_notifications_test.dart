import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/ports/notification_host.dart';
import 'package:netpouch/storage/notification_settings_json_store.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';
import 'package:netpouch/storage/terminal_identity_file_store.dart';
import 'package:netpouch/storage/transfer_history_json_store.dart';

import 'app_bootstrap_test.dart' show candidates, finish, sessionFuture;
import 'desktop_lifecycle_test.dart' show DesktopHostStub;
import 'transfer_notifications_test.dart' show NoticeHost;
import '../features/settings/transfer_history_view_model_test.dart'
    show historyRow;

void main() {
  testWidgets('正式启动恢复通知开关但不回放历史，新结果可定位，网络重试复用调度并在退出时关闭', (tester) async {
    final directory = (await tester.runAsync(
      () =>
          Directory.systemTemp.createTemp('netpouch-notifications-bootstrap-'),
    ))!;
    final host = NoticeHost();
    final desktop = DesktopHostStub();
    var opened = false;
    try {
      final terminalId = (await tester.runAsync(() async {
        final identity = await TerminalIdentityFileStore.open(directory);
        try {
          return (await identity.loadOrCreate()).terminalId;
        } finally {
          await identity.close();
        }
      }))!;
      final old = TransferRecord.fromJson({
        ...historyRow(1).toJson(),
        'localTerminalId': terminalId,
        'requesterId': terminalId,
        'activity': 'save',
        'result': 'saved',
      });
      await tester.runAsync(() async {
        await NotificationSettingsJsonStore(
          File('${directory.path}/notification_settings.json'),
        ).save(true);
        await TransferHistoryJsonStore(
          File('${directory.path}/transfer_history.json'),
        ).save([old]);
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AppBootstrap(
            desktopHost: desktop,
            notificationHost: host,
            networkPreparation: NetworkPreparation(
              queryCandidates: () => candidates([]),
            ),
            openSharedFilesStore: () async => SharedFilesJsonStore(
              File('${directory.path}/shared_files.json'),
            ),
          ),
        ),
      );
      final session = await finish(tester, sessionFuture(tester));
      opened = true;
      await tester.pumpAndSettle();
      expect(session.notifications.settings.enabled, true);
      expect(host.sent, isEmpty);
      final task = session.history.start(
        taskId: old.taskId,
        providerId: old.providerId,
        requesterId: terminalId,
        shareId: old.shareId,
        version: old.version,
        name: '新的保存.txt',
        fileSize: 3,
        direction: TransferDirection.incoming,
        activity: TransferActivity.save,
      )!;
      task.finish(TransferResult.saved);
      await finish(tester, session.history.flush());
      expect(host.sent, hasLength(1));
      host.bus.add(NoticeEvent(task.record.id, clicked: true));
      await tester.pumpAndSettle();
      expect(find.text(task.record.id), findsOneWidget);
      await finish(
        tester,
        tester.widget<AppShell>(find.byType(AppShell)).onRetryNetwork!(),
      );
      final updated = await finish(tester, sessionFuture(tester));
      expect(updated.notifications, same(session.notifications));
      expect(host.initialized, 1);
      expect(host.sent, hasLength(1));
      await finish(tester, desktop.exit!());
      opened = false;
      expect(host.disposed, true);
      expect(
        await tester.runAsync(
          () => NotificationSettingsJsonStore(
            File('${directory.path}/notification_settings.json'),
          ).load(),
        ),
        true,
      );
      expect(tester.takeException(), isNull);
    } finally {
      if (opened) await finish(tester, desktop.exit!());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });
}
