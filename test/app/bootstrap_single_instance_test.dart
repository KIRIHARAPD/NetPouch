import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/core/ports/desktop_host.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';
import 'package:netpouch/storage/terminal_identity_file_store.dart';

import 'app_bootstrap_test.dart' show candidates, finish, sessionFuture;
import 'desktop_lifecycle_test.dart' show DesktopHostStub;

class InstanceHostStub extends DesktopHostStub {
  bool busy = false;
  @override
  Future<bool> claimInstance(String directory) async {
    if (busy) {
      throw const DesktopInstanceException('已有 NetPouch 尚未就绪、正在退出或未响应，请稍后重试');
    }
    return super.claimInstance(directory);
  }
}

/// 验证重复启动在身份和业务数据之前结束，不用文件锁失败代替激活成功。
void main() {
  Future<void> mount(
    WidgetTester tester,
    Directory directory,
    InstanceHostStub host, {
    Future<SharedFilesJsonStore> Function()? open,
    Future<void> Function()? network,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: AppBootstrap(
        desktopHost: host,
        networkPreparation: NetworkPreparation(
          queryCandidates: () async {
            await network?.call();
            return candidates([]);
          },
        ),
        openSharedFilesStore:
            open ??
            () async => SharedFilesJsonStore(
              File('${directory.path}/shared_files.json'),
            ),
      ),
    ),
  );

  testWidgets('已激活已有窗口时不读取损坏数据，不创建身份锁、托盘或服务，也不显示新窗口', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-secondary-'),
    ))!;
    final identity = File('${directory.path}/terminal_identity.json');
    final host = InstanceHostStub()..primary = false;
    var networkCalls = 0;
    try {
      await tester.runAsync(() => identity.writeAsString('已有身份内容，当前启动不得读取或更改'));
      await mount(
        tester,
        directory,
        host,
        network: () async {
          networkCalls++;
        },
      );
      await finish(
        tester,
        expectLater(
          sessionFuture(tester),
          throwsA(isA<ExistingInstanceActivated>()),
        ),
      );
      await tester.pumpAndSettle();
      expect(host.completed, 1);
      expect(host.initialized, 0);
      expect(host.shown, 0);
      expect(networkCalls, 0);
      expect(
        await tester.runAsync(
          () => File('${directory.path}/app.lock').exists(),
        ),
        false,
      );
      expect(
        await tester.runAsync(identity.readAsString),
        '已有身份内容，当前启动不得读取或更改',
      );
      expect(find.text('无法读取本机数据'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });

  testWidgets('已有实例繁忙时显示中文重试，不触碰身份，之后可以重新获得所有权启动', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-instance-busy-'),
    ))!;
    final host = InstanceHostStub()..busy = true;
    var opened = false;
    try {
      await mount(tester, directory, host);
      await finish(
        tester,
        expectLater(
          sessionFuture(tester),
          throwsA(isA<DesktopInstanceException>()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('正在退出或未响应'), findsOneWidget);
      expect(host.shown, 1);
      expect(host.initialized, 0);
      expect(
        await tester.runAsync(
          () => File('${directory.path}/terminal_identity.json').exists(),
        ),
        false,
      );
      host.busy = false;
      await tester.tap(find.text('重试'));
      await tester.pump();
      await finish(tester, sessionFuture(tester));
      opened = true;
      expect(host.initialized, 1);
      await finish(tester, host.exit!());
      opened = false;
      expect(host.completed, 1);
    } finally {
      if (opened) await finish(tester, host.exit!());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });

  testWidgets('激活成功但关闭当前窗口失败时显示错误，不误启动第二套服务', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-secondary-close-'),
    ))!;
    final host = InstanceHostStub()
      ..primary = false
      ..failExit = true;
    try {
      await mount(tester, directory, host);
      await finish(
        tester,
        expectLater(
          sessionFuture(tester),
          throwsA(isA<DesktopInstanceException>()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('无法关闭当前窗口'), findsOneWidget);
      expect(host.shown, 1);
      expect(host.initialized, 0);
      expect(
        await tester.runAsync(
          () => File('${directory.path}/app.lock').exists(),
        ),
        false,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });

  testWidgets('协调后的启动仍遵守身份文件锁，不绕过旧版本或其他会话的写入保护', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-instance-lock-'),
    ))!;
    final lock = (await tester.runAsync(
      () => TerminalIdentityFileStore.open(directory),
    ))!;
    final host = InstanceHostStub();
    try {
      await mount(tester, directory, host);
      await finish(
        tester,
        expectLater(
          sessionFuture(tester),
          throwsA(isA<AppAlreadyRunningException>()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('NetPouch 已在运行'), findsOneWidget);
      expect(host.initialized, 0);
      expect(host.shown, 1);
      expect(
        await tester.runAsync(
          () => File('${directory.path}/terminal_identity.json').exists(),
        ),
        false,
      );
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(lock.close);
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });

  testWidgets('尚未取得数据目录就启动失败也显示窗口，不留下隐藏的错误页', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-instance-open-'),
    ))!;
    final host = InstanceHostStub();
    try {
      await mount(
        tester,
        directory,
        host,
        open: () async => throw const FileSystemException('模拟目录暂不可读'),
      );
      await finish(
        tester,
        expectLater(sessionFuture(tester), throwsA(isA<FileSystemException>())),
      );
      await tester.pumpAndSettle();
      expect(host.shown, 1);
      expect(host.claimed, 0);
      expect(find.text('无法读取本机数据'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });
}
