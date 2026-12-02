import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';
import 'package:netpouch/storage/terminal_identity_file_store.dart';

import 'app_bootstrap_test.dart'
    show candidates, finish, sessionFuture, RealHttpOverrides;
import '../features/workspace/subscription_update_save_test.dart'
    show UpdateHarness, updatedVersion;
import '../features/workspace/subscription_overwrite_test.dart' show overwrite;

void main() {
  Future<void> mount(WidgetTester tester, Directory directory) =>
      tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AppBootstrap(
            networkPreparation: NetworkPreparation(
              queryCandidates: () => candidates([]),
            ),
            openSharedFilesStore: () async => SharedFilesJsonStore(
              File('${directory.path}/shared_files.json'),
            ),
          ),
        ),
      );
  Future<void> close(WidgetTester tester, AppSession session) async {
    // 先卸载界面，再等待会话资源；挂载中的控件不能继续订阅已经关闭的模型。
    await tester.pumpWidget(const SizedBox.shrink());
    await finish(tester, session.runtime.close());
    await finish(tester, session.downloads.close());
    await finish(tester, session.subscriptions.close());
    await finish(tester, session.sharedFiles.close());
    await finish(tester, session.terminal.close());
  }

  testWidgets('正式启动识别已经覆盖但未登记的结果，本机模式只更新订阅且保留旧备份', (tester) async {
    final h = (await tester.runAsync(
      () => HttpOverrides.runWithHttpOverrides(() async {
        final h = await UpdateHarness.start();
        h.subscriptionStore.fail = true;
        expect(await overwrite(h), false);
        await h.model.close();
        await h.subscriptions.close();
        await h.server.close();
        return h;
      }, RealHttpOverrides()),
    ))!;
    AppSession? session;
    try {
      await mount(tester, h.journal.parent);
      final active = await finish(tester, sessionFuture(tester));
      session = active;
      final old = active.subscriptions.subscriptions.single;
      final plan = active.downloads.updateTask(old)!.replacement!;
      expect(old.file.version, isNot(updatedVersion));
      expect(await tester.runAsync(h.oldFile.readAsString), 'abc');
      expect(await finish(tester, active.downloads.saveUpdateAs(old)), true);
      expect(
        active.subscriptions.subscriptions.single.file.version,
        updatedVersion,
      );
      expect(
        await tester.runAsync(() => File(plan.backup).readAsString()),
        '用户修改过的本地内容',
      );
      expect(h.server.contentRequests, 1);
      expect(tester.takeException(), isNull);
    } finally {
      if (session != null) {
        await close(tester, session);
      } else {
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await tester.runAsync(h.close);
    }
  });

  testWidgets('正式启动恢复已保存但未登记的新版，本机模式可离线完成登记并保留旧文件', (tester) async {
    final h = (await tester.runAsync(
      () => HttpOverrides.runWithHttpOverrides(() async {
        final h = await UpdateHarness.start();
        h.subscriptionStore.fail = true;
        expect(await h.save(), false);
        await h.model.close();
        await h.subscriptions.close();
        await h.server.close();
        return h;
      }, RealHttpOverrides()),
    ))!;
    AppSession? session;
    try {
      await mount(tester, h.journal.parent);
      final active = await finish(tester, sessionFuture(tester));
      session = active;
      await tester.pumpAndSettle();
      final old = active.subscriptions.subscriptions.single;
      expect(old.file.version, isNot(updatedVersion));
      expect(active.downloads.updateTask(old)!.file.version, updatedVersion);
      await tester.tap(find.text('我订阅的'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看更新'));
      await tester.pumpAndSettle();
      expect(find.text('重试登记'), findsOneWidget);
      final accepted = Completer<void>();
      void changed() {
        if (active.subscriptions.subscriptions.single.file.version ==
                updatedVersion &&
            !active.downloads.hasPendingUpdate(old) &&
            !accepted.isCompleted) {
          accepted.complete();
        }
      }

      active.downloads.addListener(changed);
      await tester.tap(find.text('重试登记'));
      await finish(tester, accepted.future);
      active.downloads.removeListener(changed);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        active.subscriptions.subscriptions.single.file.version,
        updatedVersion,
      );
      expect(await tester.runAsync(h.oldFile.readAsString), '用户修改过的本地内容');
      expect(h.server.contentRequests, 1);
      expect(tester.takeException(), isNull);
    } finally {
      if (session != null) {
        await close(tester, session);
      } else {
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await tester.runAsync(h.close);
    }
  });

  testWidgets('新版任务清单损坏时不覆盖原记录，释放身份锁后可修复重试启动', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-update-bootstrap-'),
    ))!;
    final file = File('${directory.path}/subscription_updates.json');
    AppSession? session;
    try {
      await tester.runAsync(() => file.writeAsString('损坏的新版另存清单'));
      await mount(tester, directory);
      await finish(
        tester,
        expectLater(sessionFuture(tester), throwsFormatException),
      );
      await tester.pumpAndSettle();
      expect(find.text('无法读取本机数据'), findsOneWidget);
      expect(await tester.runAsync(file.readAsString), '损坏的新版另存清单');
      final identity = (await tester.runAsync(
        () => TerminalIdentityFileStore.open(directory),
      ))!;
      await tester.runAsync(identity.close);
      await tester.runAsync(
        () => file.writeAsString('{"version":1,"updates":[]}'),
      );
      await tester.tap(find.text('重试'));
      await tester.pump();
      final restarted = await finish(tester, sessionFuture(tester));
      session = restarted;
      await tester.pumpAndSettle();
      expect(find.text('无法读取本机数据'), findsNothing);
      expect(restarted.downloads.supportsSubscriptionUpdates, true);
    } finally {
      if (session != null) {
        await close(tester, session);
      } else {
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });
}
