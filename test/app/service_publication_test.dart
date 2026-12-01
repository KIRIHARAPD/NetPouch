import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/ports/peer_service_publisher.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';
import 'package:netpouch/storage/terminal_identity_file_store.dart';

import 'app_bootstrap_test.dart' show finish, sessionFuture, candidates;
import 'app_runtime_test.dart' show FakePublisher;

void main() {
  late Directory directory;
  late SharedFilesJsonStore store;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-publication-');
    store = SharedFilesJsonStore(File('${directory.path}/shared_files.json'));
  });
  tearDown(() => directory.deleteSync(recursive: true));

  Future<void> mount(
    WidgetTester tester,
    NetworkPreparation preparation,
    PeerServicePublisher? Function(NetworkPreparationResult) factory,
  ) => tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: AppBootstrap(
        networkPreparation: preparation,
        createPublisher: factory,
        openSharedFilesStore: () async => store,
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
    await finish(tester, session.terminal.close());
    await tester.pumpWidget(const SizedBox.shrink());
  }

  Future<AppSession> retry(WidgetTester tester) async {
    await finish(
      tester,
      tester.widget<AppShell>(find.byType(AppShell)).onRetryNetwork!(),
    );
    return current(tester);
  }

  // 用回环监听与替代发布器验证编排，不在自动化测试中发起真实 mDNS 广告。
  NetworkPreparation ready() => NetworkPreparation(
    queryCandidates: () => candidates([
      ['127.0.0.1'],
    ]),
  );

  for (final state in ['无网络', '网卡待选', '地址待选', '查询失败']) {
    testWidgets('$state时不创建或调用发布器', (tester) async {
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
          return FakePublisher();
        },
      );
      final session = await current(tester);
      expect(factories, 0);
      expect(session.runtime.isPublished, false);
      expect(session.runtime.isRunning, true);
      expect(find.text('服务已发布'), findsNothing);
      await close(tester, session);
    });
  }

  testWidgets('监听成功后发布实际端口，重试先关闭旧发布再创建新发布', (tester) async {
    final publishers = <FakePublisher>[];
    final events = <String>[];
    final reachable = <bool>[];
    await mount(tester, ready(), (_) {
      final index = publishers.length;
      final publisher = FakePublisher();
      publisher.onPublish = () async {
        events.add('发布 $index');
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          publisher.port!,
        );
        reachable.add(true);
        await socket.close();
      };
      publisher.onClose = () async {
        events.add('关闭 $index');
      };
      publishers.add(publisher);
      return publisher;
    });
    final first = await current(tester);
    expect(publishers.single.terminalId, first.terminal.identity.terminalId);
    expect(publishers.single.port, first.runtime.address!.port);
    expect(first.runtime.isPublished, true);
    expect(find.text('服务已发布'), findsOneWidget);
    expect(find.text('服务已启动'), findsNothing);
    final second = await retry(tester);
    expect(events, ['发布 0', '关闭 0', '发布 1']);
    expect(reachable, [true, true]);
    expect(publishers.first.isPublished, false);
    expect(first.runtime.isPublished, false);
    expect(second.runtime.isPublished, true);
    expect(second.terminal, same(first.terminal));
    expect(second.sharedFiles, same(first.sharedFiles));
    await close(tester, second);
    expect(publishers.last.isPublished, false);
  });

  testWidgets('HTTP 绑定失败时不发布，仍关闭已创建的发布器', (tester) async {
    final publisher = FakePublisher();
    await mount(
      tester,
      NetworkPreparation(
        queryCandidates: () => candidates([
          ['192.0.2.12'],
        ]),
      ),
      (_) => publisher,
    );
    final session = await current(tester);
    expect(session.runtimeStartError, isA<SocketException>());
    expect(session.runtime.publicationError, isNull);
    expect(publisher.publishes, 0);
    expect(publisher.closes, 1);
    expect(find.text('监听失败'), findsOneWidget);
    await close(tester, session);
  });

  testWidgets('发布失败保留本机功能和原始错误，重试后可恢复发布', (tester) async {
    final publishers = <FakePublisher>[];
    await mount(tester, ready(), (_) {
      final publisher = FakePublisher()..failPublish = publishers.isEmpty;
      publishers.add(publisher);
      return publisher;
    });
    final first = await current(tester);
    expect(first.runtime.publicationError, same(first.runtimeStartError));
    expect(first.runtime.isRunning, false);
    expect(first.runtime.isPublished, false);
    expect(find.text('服务发布失败'), findsOneWidget);
    expect(find.text('服务已发布'), findsNothing);
    expect(publishers.first.unpublishes, 1);
    await finish(tester, first.terminal.rename('保留的名称'));
    await finish(
      tester,
      first.sharedFiles.addAll([
        const SharedFile(
          name: '文件.txt',
          path: 'C:/文件.txt',
          referenceKey: 'kept',
          sizeBytes: 8,
        ),
      ]),
    );
    final second = await retry(tester);
    expect(second.runtime.publicationError, isNull);
    expect(second.runtimeStartError, isNull);
    expect(second.runtime.isPublished, true);
    expect(second.terminal, same(first.terminal));
    expect(second.terminal.identity.name, '保留的名称');
    expect(second.sharedFiles.files.single.name, '文件.txt');
    await close(tester, second);
  });

  testWidgets('撤销未确认时保留旧句柄并阻止替换，清理成功后才允许重新发布', (tester) async {
    var queries = 0;
    final publishers = <FakePublisher>[];
    await mount(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          return candidates([
            ['127.0.0.1'],
          ]);
        },
      ),
      (_) {
        final publisher = FakePublisher();
        if (publishers.isEmpty) {
          publisher.failPublish = true;
          publisher.failUnpublish = true;
          publisher.failClose = true;
        }
        publishers.add(publisher);
        return publisher;
      },
    );
    final first = await current(tester);
    expect(first.runtime.publicationError, isA<StateError>());
    expect(find.text('服务发布失败'), findsOneWidget);
    expect(publishers.first.isPublished, true);
    expect(first.runtime.isRunning, false);
    await retry(tester);
    expect(queries, 1);
    expect(publishers, hasLength(1));
    expect(find.text('网络重试失败'), findsOneWidget);
    publishers.first.failClose = false;
    publishers.first.failUnpublish = false;
    final recovered = await retry(tester);
    expect(queries, 2);
    expect(publishers, hasLength(2));
    expect(publishers.first.isPublished, false);
    expect(recovered.runtime.isPublished, true);
    await close(tester, recovered);
  });

  testWidgets('重试发布期间退出，迟到注册完成后先撤销再释放身份锁', (tester) async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final publishers = <FakePublisher>[];
    await mount(tester, ready(), (_) {
      final publisher = FakePublisher();
      if (publishers.isNotEmpty) {
        publisher.onPublish = () async {
          entered.complete();
          await release.future;
        };
      }
      publishers.add(publisher);
      return publisher;
    });
    final first = await current(tester);
    final operation = tester
        .widget<AppShell>(find.byType(AppShell))
        .onRetryNetwork!();
    await finish(tester, entered.future);
    await tester.pumpWidget(const SizedBox.shrink());
    release.complete();
    await finish(tester, operation);
    await finish(tester, first.terminal.close());
    expect(publishers, hasLength(2));
    expect(publishers.every((publisher) => !publisher.isPublished), true);
    expect(publishers.last.closes, 1);
    final reopened = await finish(
      tester,
      TerminalIdentityFileStore.open(directory),
    );
    await finish(tester, reopened.close());
  });
}
