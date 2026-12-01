import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/platform/windows_network_candidates.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';
import 'package:netpouch/storage/terminal_identity_file_store.dart';

import 'app_bootstrap_test.dart'
    show finish, sessionFuture, candidates, readMetadata, RealHttpOverrides;

void main() {
  late Directory directory;
  late SharedFilesJsonStore store;
  var opens = 0;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'netpouch-network-retry-',
    );
    store = SharedFilesJsonStore(File('${directory.path}/shared_files.json'));
    opens = 0;
  });
  tearDown(() => directory.deleteSync(recursive: true));

  Future<AppSession> boot(
    WidgetTester tester,
    NetworkPreparation preparation,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: AppBootstrap(
          networkPreparation: preparation,
          openSharedFilesStore: () async {
            opens++;
            return store;
          },
        ),
      ),
    );
    final session = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    return session;
  }

  Future<void> close(WidgetTester tester, AppSession session) async {
    await finish(tester, session.runtime.close());
    await finish(tester, session.terminal.close());
    await tester.pumpWidget(const SizedBox.shrink());
  }

  Future<void> Function() retry(WidgetTester tester) =>
      tester.widget<AppShell>(find.byType(AppShell)).onRetryNetwork!;

  Future<AppSession> retryAndWait(WidgetTester tester) async {
    await finish(tester, retry(tester)());
    final session = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    return session;
  }

  testWidgets('查询失败后可恢复，重复重试合并且保留清单、身份和未保存输入', (tester) async {
    final started = Completer<void>();
    final pending = Completer<List<WindowsNetworkCandidate>>();
    var queries = 0;
    final original = await boot(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          if (queries == 1) throw StateError('模拟首次查询失败');
          started.complete();
          return pending.future;
        },
      ),
    );
    final originalAddress = original.runtime.address!;
    await finish(tester, original.terminal.rename('已保存的名称'));
    await finish(
      tester,
      original.sharedFiles.addAll([
        const SharedFile(
          name: '保留.txt',
          path: 'C:/保留.txt',
          referenceKey: 'kept',
          sizeBytes: 8,
        ),
      ]),
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '尚未保存的名称');
    final callback = retry(tester);
    final first = callback();
    expect(callback(), same(first));
    await finish(tester, started.future);
    expect(queries, 2);
    expect(opens, 1);
    expect(original.runtime.isRunning, false);
    expect(find.text('正在重试网络'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('retry-network')))
          .onPressed,
      isNull,
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '尚未保存的名称',
    );
    // 新监听建立前，旧端口已经释放。
    await tester.runAsync(() async {
      final rebound = await ServerSocket.bind(
        InternetAddress(originalAddress.host),
        originalAddress.port,
      );
      await rebound.close();
    });
    pending.complete(
      await candidates([
        ['::1'],
      ]),
    );
    await finish(tester, first);
    final updated = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(updated.runtime, isNot(same(original.runtime)));
    expect(updated.terminal, same(original.terminal));
    expect(updated.sharedFiles, same(original.sharedFiles));
    expect(updated.downloads, same(original.downloads));
    expect(updated.sharedFiles.files.single.name, '保留.txt');
    expect(
      updated.terminal.identity.terminalId,
      original.terminal.identity.terminalId,
    );
    expect(updated.runtime.address!.host, '::1');
    expect(updated.runtimeStartError, isNull);
    expect(find.text('服务已启动'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '尚未保存的名称',
    );
    final metadata = await finish(
      tester,
      HttpOverrides.runWithHttpOverrides(
        () => readMetadata(updated),
        RealHttpOverrides(),
      ),
    );
    expect(metadata['terminalId'], original.terminal.identity.terminalId);
    expect(metadata['name'], '已保存的名称');
    expect(opens, 1);
    await close(tester, updated);
  });

  testWidgets('绑定失败后通过界面按钮重试，使用新地址恢复服务', (tester) async {
    var queries = 0;
    final pending = Completer<List<WindowsNetworkCandidate>>();
    final original = await boot(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          if (queries > 1) return pending.future;
          return candidates([
            [queries == 1 ? '192.0.2.12' : '127.0.0.1'],
          ]);
        },
      ),
    );
    expect(original.runtimeStartError, isA<SocketException>());
    expect(find.text('监听失败'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('retry-network')));
    // 点击入口返回同一个操作，可等待其完成。
    final operation = retry(tester)();
    pending.complete(
      await candidates([
        ['127.0.0.1'],
      ]),
    );
    await finish(tester, operation);
    final updated = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(queries, 2);
    expect(updated.runtime.isRunning, true);
    expect(updated.runtimeStartError, isNull);
    expect(updated.runtime.address!.host, '127.0.0.1');
    expect(find.text('监听失败'), findsNothing);
    expect(find.text('服务已启动'), findsOneWidget);
    expect(updated.terminal, same(original.terminal));
    await close(tester, updated);
  });

  testWidgets('重试查询或绑定再次失败时保留正确状态，后续仍能恢复', (tester) async {
    var queries = 0;
    final queryError = StateError('模拟再次查询失败');
    final original = await boot(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          if (queries == 2) throw queryError;
          return candidates([
            [queries == 3 ? '192.0.2.12' : '::1'],
          ]);
        },
      ),
    );
    final failedQuery = await retryAndWait(tester);
    expect(failedQuery.networkPreparation.error, same(queryError));
    expect(failedQuery.runtime.address!.host, '127.0.0.1');
    expect(find.text('网络准备失败'), findsOneWidget);
    final failedBinding = await retryAndWait(tester);
    expect(failedBinding.runtimeStartError, isA<SocketException>());
    expect(failedBinding.runtime.isRunning, false);
    expect(failedQuery.runtime.isRunning, false);
    expect(find.text('监听失败'), findsOneWidget);
    final recovered = await retryAndWait(tester);
    expect(recovered.runtime.address!.host, '::1');
    expect(recovered.runtimeStartError, isNull);
    expect(recovered.terminal, same(original.terminal));
    expect(opens, 1);
    expect(queries, 4);
    await close(tester, recovered);
  });

  testWidgets('取消网卡菜单不重启，选择后使用新查询地址且普通重试保留选择', (tester) async {
    var queries = 0;
    final started = Completer<void>();
    final pending = Completer<List<WindowsNetworkCandidate>>();
    final original = await boot(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          if (queries == 2) {
            started.complete();
            return pending.future;
          }
          return candidates([
            ['127.0.0.1'],
            [queries == 1 ? '192.0.2.18' : '127.0.0.1'],
          ]);
        },
      ),
    );
    expect(find.text('待选择网卡'), findsOneWidget);
    final originalAddress = original.runtime.address!;
    await tester.tap(find.byKey(const ValueKey('select-network')));
    await tester.pumpAndSettle();
    expect(find.text('网卡-12'), findsOneWidget);
    expect(find.text('网卡-13'), findsOneWidget);
    expect(find.text('192.0.2.18'), findsOneWidget);
    Navigator.of(tester.element(find.text('网卡-12'))).pop();
    await tester.pumpAndSettle();
    expect(queries, 1);
    expect(original.runtime.isRunning, true);
    expect(original.runtime.address, originalAddress);
    await tester.tap(find.byKey(const ValueKey('select-network')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('网卡-13'));
    await finish(tester, started.future);
    final operation = retry(tester)();
    pending.complete(
      await candidates([
        ['127.0.0.1'],
        ['::1'],
      ]),
    );
    await finish(tester, operation);
    final selected = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(selected.runtime.address!.host, '::1');
    expect(
      selected.networkPreparation.selectedInterface!.adapter.adapterName,
      '标识-13-13',
    );
    expect(selected.terminal, same(original.terminal));
    expect(selected.sharedFiles, same(original.sharedFiles));
    expect(original.runtime.isRunning, false);
    expect(find.text('服务已启动'), findsOneWidget);
    final refreshed = await retryAndWait(tester);
    expect(queries, 3);
    expect(refreshed.runtime.address!.host, '127.0.0.1');
    expect(
      refreshed.networkPreparation.selectedInterface!.adapter.adapterName,
      '标识-13-13',
    );
    expect(selected.runtime.isRunning, false);
    expect(opens, 1);
    await close(tester, refreshed);
  });

  testWidgets('所选网卡消失时不改选唯一剩余网卡，用户可重新选择', (tester) async {
    var queries = 0;
    final original = await boot(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          return candidates(
            queries == 1
                ? [
                    ['127.0.0.1'],
                    ['::1'],
                  ]
                : [
                    ['127.0.0.1'],
                  ],
          );
        },
      ),
    );
    await tester.tap(find.byKey(const ValueKey('select-network')));
    await tester.pumpAndSettle();
    final selecting = tester
        .widget<AppShell>(find.byType(AppShell))
        .onSelectNetwork!('标识-13-13');
    // 关闭菜单模拟选择完成，由启动组件重新查询当前网卡。
    Navigator.of(tester.element(find.text('网卡-13'))).pop();
    await finish(tester, selecting);
    final missing = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(
      missing.networkPreparation.status,
      NetworkPreparationStatus.selectedInterfaceUnavailable,
    );
    expect(missing.networkPreparation.candidate, isNull);
    expect(missing.networkPreparation.selectedInterface, isNull);
    expect(find.text('所选网卡不可用'), findsOneWidget);
    expect(find.text('服务已启动'), findsNothing);
    final stillMissing = await retryAndWait(tester);
    expect(
      stillMissing.networkPreparation.status,
      NetworkPreparationStatus.selectedInterfaceUnavailable,
    );
    await tester.tap(find.byKey(const ValueKey('select-network')));
    await tester.pumpAndSettle();
    expect(find.text('网卡-12'), findsOneWidget);
    final reselecting = tester
        .widget<AppShell>(find.byType(AppShell))
        .onSelectNetwork!('标识-12-12');
    Navigator.of(tester.element(find.text('网卡-12'))).pop();
    await finish(tester, reselecting);
    final restored = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(queries, 4);
    expect(restored.networkPreparation.status, NetworkPreparationStatus.ready);
    expect(find.text('服务已启动'), findsOneWidget);
    expect(restored.terminal, same(original.terminal));
    await close(tester, restored);
  });

  testWidgets('取消地址菜单不重启，选择地址后恢复服务且普通重试保留地址', (tester) async {
    var queries = 0;
    final started = Completer<void>();
    final pending = Completer<List<WindowsNetworkCandidate>>();
    final original = await boot(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          if (queries == 2) {
            started.complete();
            return pending.future;
          }
          return candidates([
            ['::1', '::2'],
          ]);
        },
      ),
    );
    expect(find.text('待选择地址'), findsOneWidget);
    final originalAddress = original.runtime.address!;
    await tester.tap(find.byKey(const ValueKey('select-network')));
    await tester.pumpAndSettle();
    expect(find.text('监听地址'), findsOneWidget);
    expect(find.text('::1'), findsOneWidget);
    Navigator.of(tester.element(find.text('监听地址'))).pop();
    await tester.pumpAndSettle();
    expect(queries, 1);
    expect(original.runtime.address, originalAddress);
    await tester.tap(find.byKey(const ValueKey('select-network')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('::1'));
    await finish(tester, started.future);
    final operation = retry(tester)();
    pending.complete(
      await candidates([
        ['::1', '::2'],
      ]),
    );
    await finish(tester, operation);
    final selected = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(selected.runtime.address!.host, '::1');
    expect(find.text('服务已启动'), findsOneWidget);
    expect(
      tester.widget<AppShell>(find.byType(AppShell)).selectedAddress,
      '::1',
    );
    expect(selected.terminal, same(original.terminal));
    expect(selected.sharedFiles, same(original.sharedFiles));
    expect(original.runtime.isRunning, false);
    final metadata = await finish(
      tester,
      HttpOverrides.runWithHttpOverrides(
        () => readMetadata(selected),
        RealHttpOverrides(),
      ),
    );
    expect(metadata['terminalId'], original.terminal.identity.terminalId);
    final refreshed = await retryAndWait(tester);
    expect(queries, 3);
    expect(opens, 1);
    expect(refreshed.runtime.address!.host, '::1');
    expect(refreshed.networkPreparation.status, NetworkPreparationStatus.ready);
    await close(tester, refreshed);
  });

  testWidgets('所选地址消失后保留不可用状态，用户可明确重新选择新地址', (tester) async {
    var queries = 0;
    final original = await boot(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          return candidates([
            queries <= 2 ? ['::1', '::2'] : ['127.0.0.1'],
          ]);
        },
      ),
    );
    await finish(
      tester,
      tester.widget<AppShell>(find.byType(AppShell)).onSelectAddress!(
        '标识-12-12',
        '::1',
      ),
    );
    final selected = await finish(tester, sessionFuture(tester));
    expect(selected.runtime.address!.host, '::1');
    final missing = await retryAndWait(tester);
    expect(
      missing.networkPreparation.status,
      NetworkPreparationStatus.selectedAddressUnavailable,
    );
    expect(missing.networkPreparation.candidate, isNull);
    expect(find.text('所选地址不可用'), findsOneWidget);
    expect(find.text('服务已启动'), findsNothing);
    final shell = tester.widget<AppShell>(find.byType(AppShell));
    expect(shell.selectedAddress, '::1');
    expect(shell.addressOptions.single.address, '127.0.0.1');
    await finish(tester, shell.onSelectAddress!('标识-12-12', '127.0.0.1'));
    final restored = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(queries, 4);
    expect(restored.runtime.address!.host, '127.0.0.1');
    expect(restored.networkPreparation.status, NetworkPreparationStatus.ready);
    expect(find.text('服务已启动'), findsOneWidget);
    expect(restored.terminal, same(original.terminal));
    await close(tester, restored);
  });

  testWidgets('切换网卡清除旧地址，迟到的地址菜单选择不能绑定另一张网卡', (tester) async {
    var queries = 0;
    final original = await boot(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          queries++;
          return candidates([
            ['::1', '::2'],
            ['::1', '::2'],
          ]);
        },
      ),
    );
    await finish(
      tester,
      tester.widget<AppShell>(find.byType(AppShell)).onSelectNetwork!(
        '标识-12-12',
      ),
    );
    await finish(
      tester,
      tester.widget<AppShell>(find.byType(AppShell)).onSelectAddress!(
        '标识-12-12',
        '::1',
      ),
    );
    final selected = await finish(tester, sessionFuture(tester));
    expect(selected.runtime.address!.host, '::1');
    final menu = find.byKey(const ValueKey('select-network'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    final oldItem = tester.widget<PopupMenuItem<AppNetworkChoice>>(
      find.byWidgetPredicate(
        (widget) =>
            widget is PopupMenuItem<AppNetworkChoice> &&
            widget.value?.address == '::1',
      ),
    );
    await finish(
      tester,
      tester.widget<AppShell>(find.byType(AppShell)).onSelectNetwork!(
        '标识-13-13',
      ),
    );
    Navigator.of(tester.element(find.text('监听地址'))).pop();
    await tester.pumpAndSettle();
    var shell = tester.widget<AppShell>(find.byType(AppShell));
    expect(shell.selectedAddress, isNull);
    expect(find.text('待选择地址'), findsOneWidget);
    tester.widget<PopupMenuButton<AppNetworkChoice>>(menu).onSelected!(
      oldItem.value!,
    );
    await tester.pumpAndSettle();
    expect(queries, 4);
    shell = tester.widget<AppShell>(find.byType(AppShell));
    expect(shell.selectedAddress, isNull);
    await finish(tester, shell.onSelectAddress!('标识-13-13', '::1'));
    final restored = await finish(tester, sessionFuture(tester));
    expect(queries, 5);
    expect(restored.runtime.address!.host, '::1');
    expect(
      restored.networkPreparation.selectedInterface!.adapter.adapterName,
      '标识-13-13',
    );
    expect(restored.terminal, same(original.terminal));
    await close(tester, restored);
  });

  for (final duringQuery in [false, true]) {
    testWidgets('重试${duringQuery ? '查询中' : '关闭旧服务时'}退出，不再启动新服务并释放身份锁', (
      tester,
    ) async {
      final started = Completer<void>();
      final pending = Completer<List<WindowsNetworkCandidate>>();
      var queries = 0;
      final original = await boot(
        tester,
        NetworkPreparation(
          queryCandidates: () {
            queries++;
            if (queries == 1) {
              return candidates([
                ['127.0.0.1'],
              ]);
            }
            started.complete();
            return pending.future;
          },
        ),
      );
      final callback = retry(tester);
      final operation = callback();
      if (duringQuery) await finish(tester, started.future);
      await tester.pumpWidget(const SizedBox.shrink());
      if (duringQuery) {
        pending.complete(
          await candidates([
            ['::1'],
          ]),
        );
      }
      await finish(tester, operation);
      await finish(tester, original.terminal.close());
      expect(original.runtime.isRunning, false);
      expect(queries, duringQuery ? 2 : 1);
      await finish(tester, callback());
      expect(queries, duringQuery ? 2 : 1);
      final reopened = await finish(
        tester,
        TerminalIdentityFileStore.open(directory),
      );
      final identity = await finish(tester, reopened.loadOrCreate());
      expect(identity.terminalId, original.terminal.identity.terminalId);
      await finish(tester, reopened.close());
    });
  }
}
