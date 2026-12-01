import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/discovery/peer_registry.dart';
import 'package:netpouch/core/discovery/peer_resolver.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';
import 'package:netpouch/core/protocol/terminal_metadata.dart';
import 'package:netpouch/core/protocol/terminal_metadata_client.dart';

const localId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const remoteId = '919108f7-52d1-4320-9bac-f847db4148a8';
const otherId = '550e8400-e29b-41d4-a716-446655440000';

PeerAddress address(int port) => PeerAddress(host: '127.0.0.1', port: port);
PeerDiscovered found(String key, int port, {String id = remoteId}) =>
    PeerDiscovered(
      serviceKey: key,
      advertisedTerminalId: id,
      addresses: [address(port)],
    );

class MetadataRequest {
  MetadataRequest(this.address, this.id);
  final PeerAddress address;
  final String id;
  final response = Completer<TerminalMetadata>();

  void succeed(String name) => response.complete(
    TerminalMetadata(
      terminalId: id,
      name: name,
      platform: PeerPlatform.windows,
    ),
  );
}

class ControlledClient extends TerminalMetadataClient {
  final requests = <MetadataRequest>[];
  @override
  Future<TerminalMetadata> fetch(
    PeerAddress address, {
    required String expectedTerminalId,
  }) {
    final request = MetadataRequest(address, expectedTerminalId);
    requests.add(request);
    return request.response.future;
  }
}

void main() {
  late ControlledClient client;
  late PeerResolver resolver;
  late PeerRegistry registry;
  var ticks = 0;
  setUp(() {
    ticks = 0;
    client = ControlledClient();
    resolver = PeerResolver(
      localTerminalId: localId,
      client: client,
      clock: () => DateTime.utc(2026, 11, 30, 10, ++ticks),
    );
    registry = PeerRegistry(resolve: resolver.resolve);
  });
  tearDown(() => registry.close());

  test('先报告待核验，再发布已核验终端；历史快照不可修改', () async {
    final changes = <PeerRegistrySnapshot>[];
    final subscription = registry.changes.listen(changes.add);
    addTearDown(subscription.cancel);
    final operation = registry.handle(found('记录', 8001));
    final pending = registry.snapshot;
    expect(pending.pendingServiceKeys, {'记录'});
    expect(pending.peers, isEmpty);
    client.requests.single.succeed('电脑');
    await operation;
    await Future<void>.delayed(Duration.zero);
    final current = registry.snapshot;
    expect(current.peers.single.name, '电脑');
    expect(current.pendingServiceKeys, isEmpty);
    expect(current.resolutions['记录']!.status, PeerResolutionStatus.verified);
    expect(changes.first, same(pending));
    expect(changes.last, same(current));
    expect(pending.peers, isEmpty);
    expect(() => current.peers.clear(), throwsUnsupportedError);
    expect(() => current.resolutions.clear(), throwsUnsupportedError);
    expect(() => pending.pendingServiceKeys.clear(), throwsUnsupportedError);
  });

  test('同一个观察在核验中重复到达只请求一次，完成后仍可重新核验', () async {
    final event = found('记录', 8001);
    final first = registry.handle(event);
    expect(registry.handle(event), same(first));
    expect(client.requests, hasLength(1));
    client.requests.first.succeed('旧名称');
    await first;
    final second = registry.handle(event);
    expect(registry.snapshot.peers, isEmpty);
    expect(client.requests, hasLength(2));
    client.requests.last.succeed('新名称');
    await second;
    expect(registry.snapshot.peers.single.name, '新名称');
  });

  test('同一记录地址更新后，旧结果晚到也不能覆盖新结果', () async {
    final old = registry.handle(found('记录', 8001));
    final fresh = registry.handle(found('记录', 8002));
    client.requests.last.succeed('新地址');
    await fresh;
    final snapshot = registry.snapshot;
    client.requests.first.succeed('旧地址');
    await old;
    expect(registry.snapshot, same(snapshot));
    expect(snapshot.peers.single.addresses, [address(8002)]);
    expect(snapshot.peers.single.name, '新地址');
  });

  test('移除后同名记录重新出现，不接收移除前的迟到结果', () async {
    final old = registry.handle(found('记录', 8001));
    await registry.handle(PeerServiceRemoved(serviceKey: '记录'));
    final fresh = registry.handle(found('记录', 8002));
    client.requests.last.succeed('重新出现');
    await fresh;
    final snapshot = registry.snapshot;
    client.requests.first.succeed('过期');
    await old;
    expect(registry.snapshot, same(snapshot));
    expect(snapshot.peers.single.addresses, [address(8002)]);
  });

  test('同一终端多条服务记录合并去重，移除其中一条保留其他记录', () async {
    final first = registry.handle(found('a', 8001));
    client.requests.last.succeed('电脑');
    await first;
    final second = registry.handle(found('b', 8001));
    client.requests.last.succeed('更新后的电脑');
    await second;
    expect(registry.snapshot.peers, hasLength(1));
    expect(registry.snapshot.peers.single.addresses, [address(8001)]);
    final before = registry.snapshot;
    await registry.handle(PeerServiceRemoved(serviceKey: 'a'));
    expect(registry.snapshot.peers.single.name, '更新后的电脑');
    expect(registry.snapshot.peers.single.isOnline, true);
    await registry.handle(PeerServiceRemoved(serviceKey: 'b'));
    expect(registry.snapshot.peers, isEmpty);
    expect(before.peers.single.isOnline, true);
    expect(before.resolutions, hasLength(2));
  });

  test('记录刷新时立即撤回旧地址，刷新失败不恢复它或影响同 ID 的其他记录', () async {
    final first = registry.handle(found('a', 8001));
    client.requests.last.succeed('电脑');
    await first;
    final second = registry.handle(found('b', 8002));
    client.requests.last.succeed('电脑');
    await second;
    final refresh = registry.handle(found('a', 8003));
    expect(registry.snapshot.peers.single.addresses, [address(8002)]);
    final error = StateError('模拟地址核验失败');
    client.requests.last.response.completeError(error);
    await refresh;
    expect(registry.snapshot.peers.single.addresses, [address(8002)]);
    expect(
      registry.snapshot.resolutions['a']!.failures[address(8003)],
      same(error),
    );
  });

  test('显示名相同的不同终端不合并，终端列表按 ID 保持固定顺序', () async {
    final first = registry.handle(found('a', 8001));
    final second = registry.handle(found('b', 8002, id: otherId));
    client.requests.last.succeed('同名电脑');
    await second;
    client.requests.first.succeed('同名电脑');
    await first;
    expect(registry.snapshot.peers.map((peer) => peer.terminalId), [
      otherId,
      remoteId,
    ]);
    expect(registry.snapshot.peers.map((peer) => peer.addresses.single), [
      address(8002),
      address(8001),
    ]);
  });

  test('同一服务记录被新 ID 使用时，旧身份的迟到结果不能恢复', () async {
    final old = registry.handle(found('记录', 8001));
    final fresh = registry.handle(found('记录', 8001, id: otherId));
    client.requests.last.succeed('新终端');
    await fresh;
    client.requests.first.succeed('旧终端');
    await old;
    expect(registry.snapshot.peers.single.terminalId, otherId);
  });

  test('多记录资料按最近成功观察时间归集，而非按整条记录完成顺序', () async {
    final slow = registry.handle(
      PeerDiscovered(
        serviceKey: 'a',
        advertisedTerminalId: remoteId,
        addresses: [address(8001), address(8003)],
      ),
    );
    client.requests.first.succeed('较旧的资料');
    await Future<void>.delayed(Duration.zero);
    final newer = registry.handle(found('b', 8002));
    client.requests.last.succeed('较新的资料');
    await newer;
    client.requests[1].response.completeError(StateError('慢地址失败'));
    await slow;
    final peer = registry.snapshot.peers.single;
    expect(peer.name, '较新的资料');
    expect(peer.lastSeenAt, DateTime.utc(2026, 11, 30, 10, 2));
    expect(peer.addresses, [address(8001), address(8002)]);
  });

  test('核验函数意外同步抛错也能结束待核验，下一次观察可以恢复', () async {
    final error = StateError('模拟核验函数异常');
    var calls = 0;
    await registry.close();
    registry = PeerRegistry(
      resolve: (event) {
        if (++calls == 1) throw error;
        return resolver.resolve(event);
      },
    );
    await registry.handle(found('记录', 8001));
    expect(registry.snapshot.pendingServiceKeys, isEmpty);
    expect(registry.snapshot.errors['记录'], same(error));
    expect(() => registry.snapshot.errors.clear(), throwsUnsupportedError);
    final retry = registry.handle(found('记录', 8001));
    client.requests.last.succeed('恢复');
    await retry;
    expect(registry.snapshot.errors, isEmpty);
    expect(registry.snapshot.peers.single.name, '恢复');
  });

  test('本机记录不发请求、不进入远端终端集合', () async {
    await registry.handle(found('本机', 8001, id: localId));
    expect(client.requests, isEmpty);
    expect(registry.snapshot.peers, isEmpty);
    expect(
      registry.snapshot.resolutions['本机']!.status,
      PeerResolutionStatus.ignoredSelf,
    );
  });

  test('单记录解析失败只撤回对应观察，忽略旧核验并可在移除后清除错误', () async {
    final good = registry.handle(found('正常', 8001));
    client.requests.last.succeed('正常终端');
    await good;
    final old = registry.handle(found('失败', 8002));
    final error = StateError('模拟解析失败');
    await registry.handle(
      PeerServiceResolutionFailed(serviceKey: '失败', error: error),
    );
    client.requests.last.succeed('过期结果');
    await old;
    expect(registry.snapshot.peers.single.addresses, [address(8001)]);
    expect(registry.snapshot.errors['失败'], same(error));
    expect(registry.snapshot.pendingServiceKeys, isEmpty);
    await registry.handle(PeerServiceRemoved(serviceKey: '失败'));
    expect(registry.snapshot.errors, isEmpty);
  });

  test('清空旧观察保留变化流，新观察可继续核验且旧请求不能恢复', () async {
    final changes = <PeerRegistrySnapshot>[];
    final subscription = registry.changes.listen(changes.add);
    addTearDown(subscription.cancel);
    final old = registry.handle(found('记录', 8001));
    registry.clear();
    expect(registry.snapshot.pendingServiceKeys, isEmpty);
    expect(registry.snapshot.resolutions, isEmpty);
    final fresh = registry.handle(found('记录', 8002));
    client.requests.last.succeed('新一轮');
    await fresh;
    final latest = registry.snapshot;
    client.requests.first.succeed('旧一轮');
    await old;
    await Future<void>.delayed(Duration.zero);
    expect(registry.snapshot, same(latest));
    expect(changes.last, same(latest));
    expect(latest.peers.single.addresses, [address(8002)]);
    await registry.close();
    final closed = registry.snapshot;
    registry.clear();
    expect(registry.snapshot, same(closed));
  });

  test('关闭不等待未完成核验或暂停订阅，迟到结果不能重新发布', () async {
    final changes = <PeerRegistrySnapshot>[];
    final subscription = registry.changes.listen(changes.add)..pause();
    final operation = registry.handle(found('记录', 8001));
    await registry.close().timeout(const Duration(seconds: 1));
    await registry.close();
    final closed = registry.snapshot;
    expect(closed.pendingServiceKeys, isEmpty);
    expect(closed.peers, isEmpty);
    client.requests.last.succeed('迟到');
    await operation;
    expect(registry.snapshot, same(closed));
    await expectLater(registry.handle(found('新记录', 8002)), throwsStateError);
    subscription.resume();
    await Future<void>.delayed(Duration.zero);
    expect(changes, hasLength(2));
    expect(changes.last, same(closed));
    await subscription.cancel();
  });

  test('移除未知记录不发送重复快照，核验结果必须对应原观察对象', () async {
    final before = registry.snapshot;
    await registry.handle(PeerServiceRemoved(serviceKey: '未知记录'));
    expect(registry.snapshot, same(before));
    await registry.close();
    registry = PeerRegistry(
      resolve: (_) => resolver.resolve(found('其他记录', 8002)),
    );
    final operation = registry.handle(found('记录', 8001));
    client.requests.last.succeed('错误关联');
    await operation;
    expect(registry.snapshot.peers, isEmpty);
    expect(registry.snapshot.errors['记录'], isA<StateError>());
  });
}
