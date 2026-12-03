import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';
import 'package:netpouch/storage/terminal_identity_file_store.dart';

import 'app_bootstrap_test.dart' show candidates, finish, sessionFuture;
import 'desktop_lifecycle_test.dart' show DesktopHostStub;

void main() {
  Future<void> mount(
    WidgetTester tester,
    Directory directory,
    DesktopHostStub host, {
    NetworkPreparation? preparation,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: AppBootstrap(
        desktopHost: host,
        networkPreparation:
            preparation ??
            NetworkPreparation(queryCandidates: () => candidates([])),
        openSharedFilesStore: () async =>
            SharedFilesJsonStore(File('${directory.path}/shared_files.json')),
      ),
    ),
  );
  testWidgets('托盘不可用的系统关闭也先标记退出，失败时保留重试窗口而不重复关闭资源', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-system-exit-'),
    ))!;
    final host = DesktopHostStub()
      ..available = false
      ..failExit = true;
    try {
      await mount(tester, directory, host);
      await finish(tester, sessionFuture(tester));
      await tester.pumpAndSettle();
      final response = await finish(
        tester,
        tester.binding.handleRequestAppExit(),
      );
      await tester.pumpAndSettle();
      expect(response, AppExitResponse.cancel);
      expect(host.closing, 1);
      expect(find.text('无法退出程序，请重试'), findsOneWidget);
      expect(find.byType(AppShell), findsNothing);
      host.failExit = false;
      await tester.tap(find.text('重试退出'));
      await finish(tester, host.exit!());
      expect(host.completed, 1);
      expect(host.closing, 1);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });

  testWidgets('设置页显式退出等待服务和历史关闭及身份锁释放，重复请求只退出一次', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-desktop-exit-'),
    ))!;
    final host = DesktopHostStub();
    try {
      await mount(tester, directory, host);
      final session = await finish(tester, sessionFuture(tester));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      final exit = find.text('退出程序');
      await tester.ensureVisible(exit);
      await tester.pumpAndSettle();
      await tester.tap(exit);
      final pending = host.exit!();
      await finish(tester, pending);
      await tester.pumpAndSettle();
      expect(host.completed, 1);
      expect(session.runtime.isRunning, false);
      expect(session.history.canWrite, false);
      final identity = (await tester.runAsync(
        () => TerminalIdentityFileStore.open(directory),
      ))!;
      await tester.runAsync(identity.close);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });
  testWidgets('原生退出失败后停留在重试页，不再操作已关闭的业务模型', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-desktop-exit-failure-'),
    ))!;
    final host = DesktopHostStub()..failExit = true;
    try {
      await mount(tester, directory, host);
      await finish(tester, sessionFuture(tester));
      await tester.pumpAndSettle();
      await finish(tester, host.exit!());
      await tester.pumpAndSettle();
      expect(find.text('无法退出程序，请重试'), findsOneWidget);
      expect(find.byType(AppShell), findsNothing);
      host.failExit = false;
      await tester.tap(find.text('重试退出'));
      await finish(tester, host.exit!());
      expect(host.completed, 1);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });

  testWidgets('网络重试期间退出等待旧运行时下线，不再创建新服务并释放身份锁', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-desktop-retry-exit-'),
    ))!;
    final host = DesktopHostStub();
    final started = Completer<void>();
    final gate = Completer<void>();
    var queries = 0;
    try {
      await mount(
        tester,
        directory,
        host,
        preparation: NetworkPreparation(
          queryCandidates: () async {
            if (++queries == 2) {
              started.complete();
              await gate.future;
            }
            return candidates([]);
          },
        ),
      );
      final active = await finish(tester, sessionFuture(tester));
      await tester.pumpAndSettle();
      final retry = tester
          .widget<AppShell>(find.byType(AppShell))
          .onRetryNetwork!();
      await finish(tester, started.future);
      final exit = host.exit!();
      await tester.pump();
      expect(host.completed, 0);
      gate.complete();
      await finish(tester, exit);
      await retry;
      expect(host.completed, 1);
      expect(active.runtime.isRunning, false);
      expect(queries, 2);
      final identity = (await tester.runAsync(
        () => TerminalIdentityFileStore.open(directory),
      ))!;
      await tester.runAsync(identity.close);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });

  testWidgets('网络准备期间退出等待启动回收资源，不创建第二个会话或泄漏身份锁', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-desktop-start-exit-'),
    ))!;
    final host = DesktopHostStub();
    final started = Completer<void>();
    final gate = Completer<void>();
    try {
      await mount(
        tester,
        directory,
        host,
        preparation: NetworkPreparation(
          queryCandidates: () async {
            started.complete();
            await gate.future;
            return candidates([]);
          },
        ),
      );
      final session = sessionFuture(tester);
      final rejected = expectLater(session, throwsStateError);
      await finish(tester, started.future);
      final closing = host.exit!();
      await tester.pump();
      expect(host.completed, 0);
      gate.complete();
      await finish(tester, closing);
      await rejected;
      expect(host.completed, 1);
      final identity = (await tester.runAsync(
        () => TerminalIdentityFileStore.open(directory),
      ))!;
      await tester.runAsync(identity.close);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });
}
