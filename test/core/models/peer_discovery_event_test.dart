import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';

const terminalId = '919108f7-52d1-4320-9bac-f847db4148a8';

void main() {
  test('解析地址去重保存，修改原列表不影响事件', () {
    final ipv4 = PeerAddress(host: '192.168.1.12', port: 8080);
    final ipv6 = PeerAddress(host: 'fe80::1234%12', port: 8080);
    final input = [ipv4, ipv4, ipv6];
    final event = PeerDiscovered(
      serviceKey: 'netpouch._tcp.local@interface12',
      advertisedTerminalId: terminalId,
      addresses: input,
    );
    input.clear();
    expect(event.addresses, [ipv4, ipv6]);
    expect(() => event.addresses.clear(), throwsUnsupportedError);
    expect(event.advertisedTerminalId, terminalId);
  });

  test('更新地址时保留服务记录键和声明的终端身份', () {
    final original = PeerDiscovered(
      serviceKey: 'service@interface12',
      advertisedTerminalId: terminalId,
      addresses: [PeerAddress(host: '192.168.1.12', port: 8080)],
    );
    final updated = PeerDiscovered(
      serviceKey: original.serviceKey,
      advertisedTerminalId: terminalId,
      addresses: [PeerAddress(host: '192.168.1.38', port: 9090)],
    );
    expect(updated.serviceKey, original.serviceKey);
    expect(updated.advertisedTerminalId, original.advertisedTerminalId);
    expect(updated.addresses.single.host, '192.168.1.38');
    expect(original.addresses.single.host, '192.168.1.12');
  });

  test('移除事件仅标识一条服务记录，不代表整台终端离线', () {
    final ethernet = PeerDiscovered(
      serviceKey: 'service@ethernet',
      advertisedTerminalId: terminalId,
      addresses: [PeerAddress(host: '192.168.1.12', port: 8080)],
    );
    final wifi = PeerDiscovered(
      serviceKey: 'service@wifi',
      advertisedTerminalId: terminalId,
      addresses: [PeerAddress(host: '192.168.1.13', port: 8080)],
    );
    final removed = PeerServiceRemoved(serviceKey: wifi.serviceKey);
    expect(removed.serviceKey, wifi.serviceKey);
    expect(removed.serviceKey, isNot(ethernet.serviceKey));
    expect(wifi.advertisedTerminalId, ethernet.advertisedTerminalId);
  });

  test('已解析的服务须有完整 UUIDv4 和至少一个地址', () {
    for (final id in ['', 'not-an-id', terminalId.toUpperCase()]) {
      expect(
        () => PeerDiscovered(
          serviceKey: 'service',
          advertisedTerminalId: id,
          addresses: [PeerAddress(host: '192.168.1.12', port: 8080)],
        ),
        throwsArgumentError,
      );
    }
    expect(
      () => PeerDiscovered(
        serviceKey: 'service',
        advertisedTerminalId: terminalId,
        addresses: [],
      ),
      throwsArgumentError,
    );
  });

  test('发现和移除事件均拒绝空白的服务记录键', () {
    for (final key in ['', ' \t\n']) {
      expect(
        () => PeerDiscovered(
          serviceKey: key,
          advertisedTerminalId: terminalId,
          addresses: [PeerAddress(host: '192.168.1.12', port: 8080)],
        ),
        throwsArgumentError,
      );
      expect(() => PeerServiceRemoved(serviceKey: key), throwsArgumentError);
      expect(
        () => PeerServiceResolutionFailed(
          serviceKey: key,
          error: StateError('解析失败'),
        ),
        throwsArgumentError,
      );
    }
  });

  test('单记录解析失败保留服务键和原始错误，不冒充终端离线事件', () {
    final error = StateError('解析失败');
    final event = PeerServiceResolutionFailed(serviceKey: '记录', error: error);
    expect(event.serviceKey, '记录');
    expect(event.error, same(error));
    expect(event, isNot(isA<PeerServiceRemoved>()));
  });

  test('适配器提供的记录键原样保留，用于匹配移除事件', () {
    const key = ' 电脑._netpouch._tcp.local@interface12 ';
    final found = PeerDiscovered(
      serviceKey: key,
      advertisedTerminalId: terminalId,
      addresses: [PeerAddress(host: '192.168.1.12', port: 8080)],
    );
    expect(found.serviceKey, key);
    expect(PeerServiceRemoved(serviceKey: found.serviceKey).serviceKey, key);
  });
}
