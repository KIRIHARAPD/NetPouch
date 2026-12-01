import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_address.dart';

const firstId = '919108f7-52d1-4320-9bac-f847db4148a8';
const secondId = '550e8400-e29b-41d4-a716-446655440000';

Peer makePeer({
  String id = firstId,
  String name = '书房电脑',
  int version = 1,
  bool online = true,
  List<PeerAddress>? addresses,
}) => Peer(
  terminalId: id,
  name: name,
  platform: PeerPlatform.windows,
  protocolVersion: version,
  addresses: addresses ?? [PeerAddress(host: '192.168.1.12', port: 8080)],
  isOnline: online,
  lastSeenAt: DateTime.utc(2026, 11, 26, 10),
);

void main() {
  test('修改 IP、端口和名称时保留终端身份', () {
    final original = makePeer();
    final updated = original.copyWith(
      name: '客厅电脑',
      addresses: [PeerAddress(host: '192.168.1.38', port: 9090)],
      lastSeenAt: DateTime.utc(2026, 11, 26, 11),
    );
    expect(updated.hasSameIdentity(original), true);
    expect(updated.name, '客厅电脑');
    expect(updated.addresses.single.host, '192.168.1.38');
    expect(original.addresses.single.host, '192.168.1.12');
  });

  test('名称相同、IP 被复用，不代表终端身份相同', () {
    final original = makePeer();
    final other = makePeer(id: secondId);
    expect(other.name, original.name);
    expect(other.addresses, original.addresses);
    expect(other.hasSameIdentity(original), false);
  });

  test('多个地址去重保存，外部不能修改地址列表', () {
    final input = [
      PeerAddress(host: '192.168.1.12', port: 8080),
      PeerAddress(host: '192.168.1.12', port: 8080),
      PeerAddress(host: 'fe80::1234%12', port: 8080),
    ];
    final peer = makePeer(addresses: input);
    input.clear();
    expect(peer.addresses.length, 2);
    expect(() => peer.addresses.clear(), throwsUnsupportedError);
  });

  test('离线时可保留最近地址和原终端身份', () {
    final original = makePeer();
    final offline = original.copyWith(isOnline: false);
    expect(offline.isOnline, false);
    expect(offline.addresses, original.addresses);
    expect(offline.hasSameIdentity(original), true);
    expect(offline.copyWith(addresses: []).addresses, isEmpty);
  });

  test('在线状态必须具有连接地址', () {
    expect(() => makePeer(addresses: []), throwsArgumentError);
    final offline = makePeer(online: false, addresses: []);
    expect(() => offline.copyWith(isOnline: true), throwsArgumentError);
  });

  test('拒绝无效的身份、名称和协议版本', () {
    expect(() => makePeer(id: 'not-an-id'), throwsArgumentError);
    expect(() => makePeer(name: ' '), throwsArgumentError);
    expect(() => makePeer(name: 'a' * 41), throwsArgumentError);
    expect(() => makePeer(version: 0), throwsArgumentError);
    // 格式合法的未来版本号予以保留，兼容性由协议层判断。
    expect(makePeer(version: 2).protocolVersion, 2);
  });

  test('地址模型校验连接字段，不判断局域网可达性', () {
    for (final host in [
      '',
      ' ',
      'http://device.local',
      'device.local/path',
      'device name',
      '[::1]',
    ]) {
      expect(() => PeerAddress(host: host, port: 8080), throwsArgumentError);
    }
    for (final port in [0, -1, 65536]) {
      expect(
        () => PeerAddress(host: '192.168.1.12', port: port),
        throwsArgumentError,
      );
    }
    expect(
      PeerAddress(host: ' device.local ', port: 65535).host,
      'device.local',
    );
    expect(PeerAddress(host: '::1', port: 1).port, 1);
  });
}
