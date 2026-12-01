import 'dart:async';
import 'dart:convert';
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
import 'package:netpouch/storage/download_checkpoints_json_store.dart';
import 'package:netpouch/storage/subscriptions_json_store.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/core/ports/download_target.dart';
import 'package:netpouch/core/transfer/download_checkpoint.dart';
import 'package:netpouch/core/models/file_subscription.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';

import '../core/transfer/file_download_test.dart'
    show advertised, terminalId, shareId, version, abcDigest;

import '../platform/windows_network_candidates_test.dart'
    show local, adapter, reader;

// 替换界面测试默认的模拟客户端，让请求实际到达本机测试监听器。
class RealHttpOverrides extends HttpOverrides {}

Future<Map<String, dynamic>> readMetadata(AppSession session) async {
  final address = session.runtime.address!;
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final request = await client.getUrl(
      Uri(
        scheme: 'http',
        host: address.host,
        port: address.port,
        path: '/v1/terminal',
      ),
    );
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw StateError('终端资料请求失败：${response.statusCode}');
    }
    return jsonDecode(await response.transform(utf8.decoder).join())
        as Map<String, dynamic>;
  } finally {
    client.close(force: true);
  }
}

Future<List<WindowsNetworkCandidate>> candidates(
  List<List<String>> addresses,
) => reader(
  [for (var i = 0; i < addresses.length; i++) local(i + 12, addresses[i])],
  [for (var i = 0; i < addresses.length; i++) adapter(i + 12, ipv6: i + 12)],
).query();

Future<AppSession> sessionFuture(WidgetTester tester) => tester
    .widget<FutureBuilder<AppSession>>(find.byType(FutureBuilder<AppSession>))
    .future!;

Future<T> finish<T>(WidgetTester tester, Future<T> future) async {
  var completed = false;
  T? result;
  Object? failure;
  StackTrace? trace;
  future.then(
    (value) {
      result = value;
      completed = true;
    },
    onError: (Object error, StackTrace stack) {
      failure = error;
      trace = stack;
      completed = true;
    },
  );
  // 同时推进虚拟帧与真实文件、套接字操作，等待设有上限。
  for (var i = 0; !completed && i < 500; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  if (!completed) throw StateError('等待启动操作完成超时');
  if (failure != null) Error.throwWithStackTrace(failure!, trace!);
  return result as T;
}

void main() {
  late Directory directory;
  late SharedFilesJsonStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-bootstrap-');
    store = SharedFilesJsonStore(File('${directory.path}/shared_files.json'));
  });

  tearDown(() => directory.deleteSync(recursive: true));

  Future<void> mount(
    WidgetTester tester,
    NetworkPreparation preparation,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: AppBootstrap(
          networkPreparation: preparation,
          openSharedFilesStore: () async => store,
        ),
      ),
    );
  }

  final cases = <(String, NetworkPreparationStatus, List<List<String>>)>[
    (
      '唯一 IPv4 地址',
      NetworkPreparationStatus.ready,
      [
        ['127.0.0.1'],
      ],
    ),
    (
      '唯一 IPv6 地址',
      NetworkPreparationStatus.ready,
      [
        ['::1'],
      ],
    ),
    ('无网络', NetworkPreparationStatus.unavailable, []),
    (
      '网卡待选',
      NetworkPreparationStatus.interfaceRequired,
      [
        ['192.168.1.12'],
        ['192.168.2.13'],
      ],
    ),
    (
      '地址待选',
      NetworkPreparationStatus.addressRequired,
      [
        ['192.168.1.12', '192.168.1.13'],
      ],
    ),
    ('查询失败', NetworkPreparationStatus.failed, []),
  ];

  for (final (name, status, addresses) in cases) {
    testWidgets('$name时按准备结果监听，本机清单仍可使用', (tester) async {
      final error = StateError('模拟网卡查询失败');
      var queries = 0;
      await tester.runAsync(() async {
        await store.save([
          const SharedFile(
            name: '已共享.txt',
            path: 'C:/已共享.txt',
            referenceKey: 'existing',
            sizeBytes: 8,
          ),
        ]);
      });
      final preparation = NetworkPreparation(
        queryCandidates: () async {
          queries++;
          // 身份和本机清单已恢复后，才开始查询网络。
          expect(
            await File('${directory.path}/terminal_identity.json').exists(),
            true,
          );
          if (status == NetworkPreparationStatus.failed) throw error;
          // 用回环地址替代真实网卡，验证地址传递时不开放测试机局域网端口。
          return candidates(addresses);
        },
      );
      await mount(tester, preparation);
      final session = await finish(tester, sessionFuture(tester));
      await tester.pumpAndSettle();

      expect(queries, 1);
      expect(session.networkPreparation.status, status);
      expect(
        session.networkPreparation.error,
        status == NetworkPreparationStatus.failed ? same(error) : isNull,
      );
      expect(session.sharedFiles.files.single.name, '已共享.txt');
      expect(session.runtime.isRunning, true);
      expect(session.runtimeStartError, isNull);
      expect(find.byType(AppShell), findsOneWidget);
      expect(find.text('已共享.txt'), findsOneWidget);
      final expectedLabel = switch (status) {
        NetworkPreparationStatus.ready => '服务已启动',
        NetworkPreparationStatus.unavailable => '本机模式',
        NetworkPreparationStatus.interfaceRequired => '待选择网卡',
        NetworkPreparationStatus.selectedInterfaceUnavailable => '所选网卡不可用',
        NetworkPreparationStatus.addressRequired => '待选择地址',
        NetworkPreparationStatus.selectedAddressUnavailable => '所选地址不可用',
        NetworkPreparationStatus.failed => '网络准备失败',
      };
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('app-network-status')))
            .data,
        expectedLabel,
      );
      if (status == NetworkPreparationStatus.ready) {
        expect(
          session.networkPreparation.bindAddress!.address,
          addresses.single.single,
        );
        expect(session.runtime.address!.host, addresses.single.single);
      } else {
        expect(session.networkPreparation.bindAddress, isNull);
        expect(session.runtime.address!.host, '127.0.0.1');
      }
      final metadata = await finish(
        tester,
        HttpOverrides.runWithHttpOverrides(
          () => readMetadata(session),
          RealHttpOverrides(),
        ),
      );
      expect(metadata['terminalId'], session.terminal.identity.terminalId);

      // 页面重建不会重新执行网络准备。
      await tester.pump();
      expect(queries, 1);
      final bound = session.runtime.address!;
      await finish(tester, session.runtime.close());
      await finish(tester, session.terminal.close());
      await tester.pumpWidget(const SizedBox.shrink());
      expect(session.runtime.isRunning, false);
      await tester.runAsync(() async {
        final replacement = await ServerSocket.bind(
          InternetAddress(bound.host),
          bound.port,
          v6Only: InternetAddress(bound.host).type == InternetAddressType.IPv6,
        );
        await replacement.close();
      });
    });
  }

  testWidgets('准备好的地址已失效时关闭运行时，保留错误且仍可修改本机清单和名称', (tester) async {
    // 文档示例地址不应配置在测试机上；先检查，避免误将可绑定地址当作失败场景。
    const unavailableAddress = '192.0.2.12';
    await tester.runAsync(() async {
      final interfaces = await NetworkInterface.list(includeLoopback: true);
      expect(
        interfaces
            .expand((item) => item.addresses)
            .any((address) => address.address == unavailableAddress),
        false,
        reason: '绑定失败用例需要未分配给本机的地址',
      );
    });
    await mount(
      tester,
      NetworkPreparation(
        queryCandidates: () => candidates([
          [unavailableAddress],
        ]),
      ),
    );
    final session = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(session.networkPreparation.status, NetworkPreparationStatus.ready);
    expect(session.networkPreparation.error, isNull);
    expect(session.runtimeStartError, isA<SocketException>());
    expect(session.runtime.isRunning, false);
    expect(session.runtime.address, isNull);
    expect(find.byType(AppShell), findsOneWidget);
    expect(find.text('监听失败'), findsOneWidget);
    expect(find.text('服务已启动'), findsNothing);
    expect(find.text('无法启动本机服务'), findsNothing);
    await finish(
      tester,
      expectLater(session.runtime.start(), throwsStateError),
    );
    await finish(
      tester,
      session.sharedFiles.addAll([
        const SharedFile(
          name: '本机文件.txt',
          path: 'C:/本机文件.txt',
          referenceKey: 'local',
          sizeBytes: 3,
        ),
      ]),
    );
    await finish(tester, session.terminal.rename('仍可使用的本机'));
    expect(session.sharedFiles.files.single.name, '本机文件.txt');
    expect(session.terminal.identity.name, '仍可使用的本机');
    await finish(tester, session.runtime.close());
    await finish(tester, session.terminal.close());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      final reopened = await TerminalIdentityFileStore.open(directory);
      await reopened.close();
    });
  });

  testWidgets('网络查询期间关闭页面，完成后终止启动并释放身份文件锁', (tester) async {
    final started = Completer<void>();
    final pending = Completer<List<WindowsNetworkCandidate>>();
    await mount(
      tester,
      NetworkPreparation(
        queryCandidates: () {
          started.complete();
          return pending.future;
        },
      ),
    );
    final future = sessionFuture(tester);
    await finish(tester, started.future);
    await tester.pumpWidget(const SizedBox.shrink());
    {
      final failure = expectLater(
        future,
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            '关闭原因',
            '应用在启动过程中已关闭',
          ),
        ),
      );
      pending.complete([]);
      await finish(tester, failure);
    }
    await tester.runAsync(() async {
      final reopened = await TerminalIdentityFileStore.open(directory);
      await reopened.close();
    });
  });

  testWidgets('正式启动恢复持久断点及订阅，保持暂停且不自动请求来源', (tester) async {
    final saved = FileSubscription(
      sourceTerminalId: terminalId,
      sourceName: '提供方',
      sourcePlatform: PeerPlatform.windows,
      file: advertised(),
      createdAt: DateTime.utc(2026),
    );
    await tester.runAsync(() async {
      final destination = '${directory.path}/恢复.txt';
      final target = await LocalDownloadTargetFactory().create(
        destination,
      ) as PersistentDownloadTarget;
      await target.write([97]);
      await target.suspend();
      await DownloadCheckpointsJsonStore(
        File('${directory.path}/download_checkpoints.json'),
      ).save([
        DownloadCheckpoint(
          terminalId: terminalId,
          shareId: shareId,
          version: version,
          destination: destination,
          received: 1,
          total: 3,
          sha256Hex: abcDigest,
          prefixSha256: 'ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb',
          temporaryId: target.temporaryId,
          parentPath: target.parentPath,
        ),
      ]);
      await SubscriptionsJsonStore(File('${directory.path}/subscriptions.json'))
          .save([saved]);
    });
    await mount(tester, NetworkPreparation(queryCandidates: () async => []));
    final session = await finish(tester, sessionFuture(tester));
    expect(session.downloads.state(saved)!.phase, DownloadPhase.paused);
    expect(session.downloads.state(saved)!.received, 1);
    expect(session.downloads.canResume(saved), true);
    expect(session.downloads.busy, false);
    expect(session.subscriptions.subscriptions.single.key, saved.key);
    await finish(tester, session.runtime.close());
    await finish(tester, session.downloads.close());
    await finish(tester, session.terminal.close());
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('检查点损坏时不覆盖记录、不启动网络，修复后可重试并重新获取身份锁', (tester) async {
    final file = File('${directory.path}/download_checkpoints.json');
    await tester.runAsync(() => file.writeAsString('损坏检查点'));
    var queries = 0;
    await mount(
      tester,
      NetworkPreparation(
        queryCandidates: () async {
          queries++;
          return [];
        },
      ),
    );
    await finish(
      tester,
      expectLater(sessionFuture(tester), throwsFormatException),
    );
    await tester.pumpAndSettle();
    expect(queries, 0);
    expect(await tester.runAsync(file.readAsString), '损坏检查点');
    expect(find.text('无法读取本机数据'), findsOneWidget);
    await tester.runAsync(() => DownloadCheckpointsJsonStore(file).save([]));
    await tester.tap(find.text('重试'));
    await tester.pump();
    final session = await finish(tester, sessionFuture(tester));
    expect(queries, 1);
    await finish(tester, session.runtime.close());
    await finish(tester, session.downloads.close());
    await finish(tester, session.terminal.close());
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('本机数据恢复失败时不查询网络，修复后重试可完成准备', (tester) async {
    await tester.runAsync(() => store.file.writeAsString('损坏的清单'));
    var queries = 0;
    await mount(
      tester,
      NetworkPreparation(
        queryCandidates: () async {
          queries++;
          return [];
        },
      ),
    );
    await finish(
      tester,
      expectLater(sessionFuture(tester), throwsA(isA<FormatException>())),
    );
    await tester.pumpAndSettle();
    expect(queries, 0);
    expect(find.text('无法读取本机数据'), findsOneWidget);
    await tester.runAsync(() => store.save([]));
    await tester.tap(find.text('重试'));
    await tester.pump();
    final session = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    expect(queries, 1);
    expect(
      session.networkPreparation.status,
      NetworkPreparationStatus.unavailable,
    );
    expect(find.byType(AppShell), findsOneWidget);
    await finish(tester, session.runtime.close());
    await finish(tester, session.terminal.close());
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
