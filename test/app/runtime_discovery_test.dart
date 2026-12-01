import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/app_runtime.dart';
import 'package:netpouch/core/discovery/peer_registry.dart';
import 'package:netpouch/core/discovery/peer_resolver.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/protocol/local_http_server.dart';
import 'package:netpouch/core/protocol/terminal_metadata.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';

import 'app_runtime_test.dart' show FakeDiscovery, FakePublisher;
import '../core/discovery/peer_registry_test.dart'
    show ControlledClient, found, address, localId, remoteId;

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late TerminalIdentityRepository terminal;
  late ControlledClient client;
  late PeerRegistry registry;
  late FakeDiscovery discovery;
  late FakePublisher publisher;
  late AppRuntime runtime;
  setUp(() {
    terminal = TerminalIdentityRepository(
      identity: const TerminalIdentity(terminalId: localId, name: '本机'),
    );
    client = ControlledClient();
    registry = PeerRegistry(
      resolve: PeerResolver(localTerminalId: localId, client: client).resolve,
    );
    discovery = FakeDiscovery();
    publisher = FakePublisher();
    runtime = AppRuntime(
      terminalRepository: terminal,
      platform: PeerPlatform.windows,
      discovery: discovery,
      publisher: publisher,
      peerRegistry: registry,
    );
  });
  tearDown(() async {
    discovery.failClose = false;
    discovery.failStop = false;
    publisher.failClose = false;
    publisher.failUnpublish = false;
    await runtime.close();
    await terminal.close();
    for (final request in client.requests) {
      if (!request.response.isCompleted) {
        request.response.completeError(StateError('测试结束'));
      }
    }
    await settle();
  });

  test('浏览启动前已经订阅，最初事件可核验并通过快照及变化流提供', () async {
    final changes = <PeerRegistrySnapshot>[];
    final subscription = runtime.peerChanges.listen(changes.add);
    addTearDown(subscription.cancel);
    var subscribed = false;
    discovery.onStart = () async {
      subscribed = discovery.hasListener;
      discovery.emit(found('初始记录', 8001));
    };
    await runtime.start();
    await settle();
    expect(subscribed, true);
    expect(client.requests, hasLength(1));
    expect(runtime.peerSnapshot.pendingServiceKeys, {'初始记录'});
    client.requests.single.succeed('远端');
    await settle();
    expect(runtime.peerSnapshot.peers.single.name, '远端');
    expect(changes.last, same(runtime.peerSnapshot));
    expect(runtime.discoveryError, isNull);
  });

  test('更新和移除事件进入管理器，旧核验结果不能恢复旧地址', () async {
    await runtime.start();
    discovery.emit(found('记录', 8001));
    await settle();
    discovery.emit(found('记录', 8002));
    await settle();
    client.requests.last.succeed('新地址');
    await settle();
    client.requests.first.succeed('旧地址');
    await settle();
    expect(runtime.peerSnapshot.peers.single.addresses, [address(8002)]);
    discovery.emit(PeerServiceRemoved(serviceKey: '记录'));
    await settle();
    expect(runtime.peerSnapshot.peers, isEmpty);
  });

  test('事件流异常使当前观察失效，保留 HTTP 和发布，重启后只接收新一轮事件', () async {
    await runtime.start();
    discovery.emit(found('旧记录', 8001));
    await settle();
    final error = StateError('模拟浏览运行故障');
    discovery.emitError(error);
    await settle();
    expect(runtime.discoveryError, same(error));
    expect(runtime.peerSnapshot.pendingServiceKeys, isEmpty);
    expect(runtime.isRunning, true);
    expect(runtime.isPublished, true);
    client.requests.first.succeed('过期');
    discovery.emit(found('故障后的记录', 8003));
    await settle();
    expect(runtime.peerSnapshot.peers, isEmpty);
    expect(client.requests, hasLength(1));
    await runtime.start();
    expect(runtime.discoveryError, isNull);
    expect(discovery.starts, 2);
    expect(discovery.stops, 1);
    discovery.emit(found('新记录', 8002));
    await settle();
    expect(client.requests, hasLength(2));
    client.requests.last.succeed('新一轮');
    await settle();
    expect(runtime.peerSnapshot.peers.single.addresses, [address(8002)]);
  });

  test('事件流意外结束会保留故障，已结束的流不能被当成重启成功', () async {
    await runtime.start();
    await discovery.finishEvents();
    expect(runtime.discoveryError, isA<StateError>());
    expect(runtime.peerSnapshot.peers, isEmpty);
    await expectLater(runtime.start(), throwsStateError);
    expect(runtime.isRunning, false);
    expect(publisher.isPublished, false);
  });

  test('浏览启动失败清除已经接收的观察，重试不会接收上一轮迟到结果', () async {
    discovery.failStart = true;
    discovery.onStart = () async {
      discovery.emit(found('记录', 8001));
      await settle();
    };
    await expectLater(runtime.start(), throwsStateError);
    expect(runtime.discoveryError, isA<StateError>());
    expect(discovery.hasListener, false);
    expect(runtime.peerSnapshot.pendingServiceKeys, isEmpty);
    discovery.failStart = false;
    discovery.onStart = null;
    await runtime.start();
    client.requests.first.succeed('上一轮');
    await settle();
    expect(runtime.peerSnapshot.peers, isEmpty);
    expect(runtime.discoveryError, isNull);
    discovery.emit(found('记录', 8002));
    await settle();
    client.requests.last.succeed('当前轮');
    await settle();
    expect(runtime.peerSnapshot.peers.single.addresses, [address(8002)]);
  });

  test('故障后的旧浏览停止失败时仍撤销发布并释放 HTTP，清理成功后才能重启', () async {
    final bound = await runtime.start();
    discovery.emitError(StateError('模拟运行故障'));
    await settle();
    discovery.failStop = true;
    await expectLater(runtime.start(), throwsStateError);
    expect(discovery.hasListener, false);
    expect(runtime.isRunning, false);
    expect(publisher.isPublished, false);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      bound.port,
    );
    await replacement.close();
    discovery.emit(found('不再接收', 8001));
    await settle();
    expect(client.requests, isEmpty);
    discovery.failStop = false;
    await runtime.start();
    expect(discovery.starts, 2);
    expect(runtime.discoveryError, isNull);
  });

  test('关闭请求立即撤回观察，不等待暂停的快照订阅才继续清理发布和 HTTP', () async {
    await runtime.start();
    discovery.emit(found('记录', 8001));
    await settle();
    client.requests.single.succeed('远端');
    await settle();
    final paused = runtime.peerChanges.listen((_) {})..pause();
    final entered = Completer<void>();
    final release = Completer<void>();
    publisher.onClose = () async {
      entered.complete();
      await release.future;
    };
    final closing = runtime.close();
    expect(runtime.peerSnapshot.peers, isEmpty);
    discovery.emit(found('关闭后的事件', 8002));
    await entered.future.timeout(const Duration(seconds: 1));
    expect(client.requests, hasLength(1));
    release.complete();
    await closing;
    await paused.cancel();
    expect(discovery.hasListener, false);
    expect(runtime.isRunning, false);
  });

  test('关闭后的迟到核验不能更新快照，变化流正常结束', () async {
    var done = false;
    final subscription = runtime.peerChanges.listen(
      (_) {},
      onDone: () {
        done = true;
      },
    );
    addTearDown(subscription.cancel);
    await runtime.start();
    discovery.emit(found('记录', 8001));
    await settle();
    await runtime.close();
    final closed = runtime.peerSnapshot;
    client.requests.single.succeed('迟到');
    await settle();
    expect(runtime.peerSnapshot, same(closed));
    expect(done, true);
    expect(closed.peers, isEmpty);
  });

  test('发现器关闭失败也关闭记录管理器，重复清理不会重新打开变化流', () async {
    await runtime.start();
    discovery.failClose = true;
    await expectLater(runtime.close(), throwsStateError);
    await expectLater(registry.handle(found('新记录', 8001)), throwsStateError);
    expect(publisher.isPublished, false);
    expect(runtime.peerSnapshot.peers, isEmpty);
    discovery.failClose = false;
    await runtime.close();
    expect(discovery.closes, 2);
    expect(runtime.isRunning, false);
  });

  test('默认核验器可从真实 HTTP 服务读取资料，并过滤本机发现记录', () async {
    final remote = LocalHttpServer(
      metadataProvider: () => TerminalMetadata(
        terminalId: remoteId,
        name: '真实回环终端',
        platform: PeerPlatform.windows,
      ),
    );
    addTearDown(remote.stop);
    final remoteAddress = await remote.start();
    final source = FakeDiscovery();
    final configured = AppRuntime(
      terminalRepository: terminal,
      platform: PeerPlatform.windows,
      discovery: source,
    );
    addTearDown(configured.close);
    final verified = configured.peerChanges.firstWhere(
      (value) => value.peers.isNotEmpty,
    );
    source.onStart = () async {
      source.emit(
        PeerDiscovered(
          serviceKey: '真实服务',
          advertisedTerminalId: remoteId,
          addresses: [remoteAddress],
        ),
      );
    };
    await configured.start();
    final result = await verified.timeout(const Duration(seconds: 10));
    expect(result.peers.single.name, '真实回环终端');
    expect(result.peers.single.addresses, [remoteAddress]);
    source.emit(
      PeerDiscovered(
        serviceKey: '本机服务',
        advertisedTerminalId: localId,
        addresses: [configured.address!],
      ),
    );
    await settle();
    expect(configured.peerSnapshot.peers, hasLength(1));
    expect(
      configured.peerSnapshot.resolutions['本机服务']!.status,
      PeerResolutionStatus.ignoredSelf,
    );
  });
}
