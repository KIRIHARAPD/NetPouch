import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';
import 'package:netpouch/core/ports/peer_discovery.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';

import 'app_bootstrap_test.dart' show finish, sessionFuture, candidates;
import 'app_runtime_test.dart' show FakeDiscovery, FakePublisher;

void main() {
  late Directory directory;
  late SharedFilesJsonStore store;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-browser-');
    store = SharedFilesJsonStore(File('${directory.path}/shared_files.json'));
  });
  tearDown(() => directory.deleteSync(recursive: true));

  NetworkPreparation ready() => NetworkPreparation(
    queryCandidates: () => candidates([
      ['127.0.0.1'],
    ]),
  );

  Future<void> mount(
    WidgetTester tester,
    NetworkPreparation preparation,
    PeerDiscovery? Function(NetworkPreparationResult) factory, {
    FakePublisher? publisher,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: AppBootstrap(
        networkPreparation: preparation,
        createPublisher: (_) => publisher ?? FakePublisher(),
        createDiscovery: factory,
        openSharedFilesStore: () async => store,
      ),
    ),
  );

  Future<AppSession> current(WidgetTester tester) async {
    final session = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    return session;
  }

  Future<AppSession> retry(WidgetTester tester) async {
    await finish(
      tester,
      tester.widget<AppShell>(find.byType(AppShell)).onRetryNetwork!(),
    );
    return current(tester);
  }

  Future<void> close(WidgetTester tester, AppSession session) async {
    await finish(tester, session.runtime.close());
    await finish(tester, session.terminal.close());
    await tester.pumpWidget(const SizedBox.shrink());
  }

  // 用替代浏览器和回环监听验证应用编排，不启动原生 mDNS。
  for (final state in ['无网络', '网卡待选', '地址待选', '查询失败']) {
    testWidgets('$state时不创建发现器', (tester) async {
      var factories = 0;
      await mount(
        tester,
        NetworkPreparation(
          queryCandidates: () {
            if (state == '查询失败') throw StateError('模拟查询失败');
            return candidates(switch (state) {
              '无网络' => [],
              '网卡待选' => [
                ['127.0.0.1'],
                ['::1'],
              ],
              _ => [
                ['127.0.0.1', '127.0.0.2'],
              ],
            });
          },
        ),
        (_) {
          factories++;
          return FakeDiscovery();
        },
      );
      final session = await current(tester);
      expect(factories, 0);
      expect(session.runtime.isRunning, true);
      await close(tester, session);
    });
  }

  testWidgets('发布成功且订阅就绪后才浏览，重试关闭旧实例并保留身份与清单', (tester) async {
    final browsers = <FakeDiscovery>[];
    final publisher = FakePublisher();
    final startStates = <bool>[];
    await mount(tester, ready(), (_) {
      final browser = FakeDiscovery();
      browser.onStart = () async {
        startStates.add(publisher.isPublished && browser.hasListener);
      };
      browsers.add(browser);
      return browser;
    }, publisher: publisher);
    final first = await current(tester);
    expect(startStates, [true]);
    expect(browsers.single.isBrowsing, true);
    final second = await retry(tester);
    expect(browsers.first.closes, 1);
    expect(browsers.last.starts, 1);
    expect(second.terminal, same(first.terminal));
    expect(second.sharedFiles, same(first.sharedFiles));
    await close(tester, second);
    expect(browsers.last.closes, 1);
  });

  testWidgets('浏览启动失败显示中文状态，改名可用且重试恢复', (tester) async {
    final browsers = <FakeDiscovery>[];
    await mount(tester, ready(), (_) {
      final browser = FakeDiscovery()..failStart = browsers.isEmpty;
      browsers.add(browser);
      return browser;
    });
    final first = await current(tester);
    expect(find.text('设备发现失败'), findsOneWidget);
    expect(first.runtime.discoveryError, same(first.runtimeStartError));
    expect(first.runtime.isRunning, false);
    expect(browsers.first.closes, 1);
    await finish(tester, first.terminal.rename('保留的终端名称'));
    final second = await retry(tester);
    expect(find.text('设备发现失败'), findsNothing);
    expect(second.runtime.isRunning, true);
    expect(second.terminal.identity.name, '保留的终端名称');
    await close(tester, second);
  });

  testWidgets('单记录失败不影响浏览，整轮故障立即更新界面并可重试', (tester) async {
    final browsers = <FakeDiscovery>[];
    await mount(tester, ready(), (_) {
      final browser = FakeDiscovery();
      browsers.add(browser);
      return browser;
    });
    final first = await current(tester);
    browsers.first.emit(
      PeerServiceResolutionFailed(
        serviceKey: '异常记录',
        error: const FormatException('模拟记录无效'),
      ),
    );
    await tester.pumpAndSettle();
    expect(first.runtime.peerSnapshot.errors.keys, ['异常记录']);
    expect(first.runtime.discoveryError, isNull);
    expect(find.text('设备发现失败'), findsNothing);
    final failure = StateError('模拟整轮浏览故障');
    browsers.first.emitError(failure);
    await tester.pumpAndSettle();
    expect(first.runtime.discoveryError, same(failure));
    expect(first.runtime.peerSnapshot.errors, isEmpty);
    expect(find.text('设备发现失败'), findsOneWidget);
    expect(first.runtime.isRunning, true);
    expect(first.runtime.isPublished, true);
    final second = await retry(tester);
    expect(browsers.first.closes, 1);
    expect(browsers.last.isBrowsing, true);
    expect(second.runtime.discoveryError, isNull);
    expect(find.text('设备发现失败'), findsNothing);
    await close(tester, second);
  });

  testWidgets('发布失败时不启动浏览，并关闭已创建的发现器', (tester) async {
    final browser = FakeDiscovery();
    await mount(
      tester,
      ready(),
      (_) => browser,
      publisher: FakePublisher()..failPublish = true,
    );
    final session = await current(tester);
    expect(browser.starts, 0);
    expect(browser.closes, 1);
    expect(find.text('服务发布失败'), findsOneWidget);
    await close(tester, session);
  });

  testWidgets('旧发现器关闭失败时保留句柄，清理成功后才能创建新实例', (tester) async {
    final browsers = <FakeDiscovery>[];
    await mount(tester, ready(), (_) {
      final browser = FakeDiscovery();
      browsers.add(browser);
      return browser;
    });
    final first = await current(tester);
    browsers.first.failClose = true;
    await retry(tester);
    expect(browsers, hasLength(1));
    expect(find.text('网络重试失败'), findsOneWidget);
    browsers.first.failClose = false;
    final second = await retry(tester);
    expect(browsers, hasLength(2));
    expect(second.terminal, same(first.terminal));
    expect(browsers.last.isBrowsing, true);
    await close(tester, second);
  });
}
