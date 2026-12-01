import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';
import 'package:netpouch/storage/subscriptions_json_store.dart';
import 'package:netpouch/storage/terminal_identity_file_store.dart';

import 'app_bootstrap_test.dart' show candidates, finish, sessionFuture;
import '../core/subscriptions/subscriptions_repository_test.dart'
    show subscription;

void main() {
  late Directory directory;
  late File subscriptionsFile;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'netpouch-subscriptions-start-',
    );
    subscriptionsFile = File('${directory.path}/subscriptions.json');
  });
  tearDown(() => directory.deleteSync(recursive: true));

  Future<void> mount(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: AppBootstrap(
        networkPreparation: NetworkPreparation(
          queryCandidates: () => candidates([]),
        ),
        openSharedFilesStore: () async =>
            SharedFilesJsonStore(File('${directory.path}/shared_files.json')),
      ),
    ),
  );

  Future<AppSession> current(WidgetTester tester) async {
    final session = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    return session;
  }

  Future<void> close(WidgetTester tester, AppSession session) async {
    await finish(tester, session.runtime.close());
    await finish(tester, session.subscriptions.close());
    await finish(tester, session.terminal.close());
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets('启动恢复离线来源的订阅，重试网络复用仓库，重启后仍保留', (tester) async {
    await finish(
      tester,
      SubscriptionsJsonStore(subscriptionsFile).save([subscription()]),
    );
    await mount(tester);
    final first = await current(tester);
    final terminalId = first.terminal.identity.terminalId;
    await tester.tap(find.text('我订阅的'));
    await tester.pumpAndSettle();
    expect(find.text('文件.txt'), findsOneWidget);
    expect(find.text('未下载'), findsOneWidget);
    expect(find.text('来源暂不可用'), findsOneWidget);
    await finish(
      tester,
      tester.widget<AppShell>(find.byType(AppShell)).onRetryNetwork!(),
    );
    final second = await current(tester);
    expect(second.subscriptions, same(first.subscriptions));
    expect(find.text('文件.txt'), findsOneWidget);
    await close(tester, second);
    await mount(tester);
    final restarted = await current(tester);
    expect(restarted.terminal.identity.terminalId, terminalId);
    expect(restarted.subscriptions.subscriptions.single.file.name, '文件.txt');
    await close(tester, restarted);
  });

  testWidgets('订阅清单损坏时保留原文件并释放身份锁，修复后重试恢复', (tester) async {
    await finish(tester, subscriptionsFile.writeAsString('损坏的订阅数据'));
    await mount(tester);
    await finish(
      tester,
      expectLater(sessionFuture(tester), throwsA(isA<FormatException>())),
    );
    await tester.pumpAndSettle();
    expect(find.text('无法读取本机数据'), findsOneWidget);
    expect(await finish(tester, subscriptionsFile.readAsString()), '损坏的订阅数据');
    final identity = await finish(
      tester,
      TerminalIdentityFileStore.open(directory),
    );
    await finish(tester, identity.close());
    await finish(
      tester,
      SubscriptionsJsonStore(subscriptionsFile).save([subscription()]),
    );
    await tester.tap(find.text('重试'));
    await tester.pump();
    final session = await current(tester);
    expect(session.subscriptions.subscriptions, hasLength(1));
    await close(tester, session);
  });

  testWidgets('首次启动无订阅文件时保留空列表，界面订阅仓库即会话仓库', (tester) async {
    await mount(tester);
    final session = await current(tester);
    expect(await finish(tester, subscriptionsFile.exists()), false);
    expect(
      tester.widget<AppShell>(find.byType(AppShell)).subscriptionsRepository,
      same(session.subscriptions),
    );
    await finish(tester, session.subscriptions.add(subscription()));
    await tester.tap(find.text('我订阅的'));
    await tester.pumpAndSettle();
    expect(find.text('文件.txt'), findsOneWidget);
    expect(
      (await finish(
        tester,
        SubscriptionsJsonStore(subscriptionsFile).load(),
      )).single.key,
      subscription().key,
    );
    await close(tester, session);
  });
}
