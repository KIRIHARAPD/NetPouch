import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/features/workspace/terminal_selection_view_model.dart';

const localId = '919108f7-52d1-4320-9bac-f847db4148a8';
const peerId = '919108f7-52d1-4320-9bac-f847db4148a9';
const otherId = '919108f7-52d1-4320-9bac-f847db4148aa';

Peer peer({
  String id = peerId,
  String name = '同名终端',
  String host = '192.168.1.12',
  bool online = true,
}) => Peer(
  terminalId: id,
  name: name,
  platform: PeerPlatform.android,
  protocolVersion: 1,
  addresses: [PeerAddress(host: host, port: 8080)],
  isOnline: online,
  lastSeenAt: DateTime.utc(2026),
);

void main() {
  test('本机固定保留，同名终端按完整 ID 选择，快照不可修改', () {
    final model = TerminalSelectionViewModel(
      localName: '本机',
      localTerminalId: localId,
      verifiedPeers: [
        peer(id: localId),
        peer(),
        peer(id: otherId),
      ],
    );
    addTearDown(model.dispose);
    expect(model.isLocal, true);
    expect(model.peers.map((p) => p.terminalId), [peerId, otherId]);
    expect(() => model.peers.clear(), throwsUnsupportedError);
    model.select(otherId);
    expect(model.selectedPeer!.terminalId, otherId);
    model.select(null);
    expect(model.isLocal, true);
  });

  test('改名换址及重新排序保留选择，读取新快照而非旧对象', () {
    final model = TerminalSelectionViewModel(
      localName: '本机',
      verifiedPeers: [peer()],
    );
    addTearDown(model.dispose);
    model.select(peerId);
    model.update(
      localName: '本机新名称',
      verifiedPeers: [
        peer(id: otherId),
        peer(name: '新名称', host: '192.168.1.22'),
      ],
    );
    expect(model.selectedId, peerId);
    expect(model.selectedPeer!.name, '新名称');
    expect(model.selectedPeer!.addresses.single.host, '192.168.1.22');
    expect(model.localName, '本机新名称');
  });

  test('选中记录消失回到本机，忽略旧面板的迟到选择', () {
    final model = TerminalSelectionViewModel(
      localName: '本机',
      verifiedPeers: [peer()],
    );
    addTearDown(model.dispose);
    model.select(peerId);
    model.update(localName: '本机', verifiedPeers: []);
    model.select(peerId);
    expect(model.selectedPeer, isNull);
    expect(model.isLocal, true);
  });

  test('不可达记录不进入可选列表，同 ID 的重复记录只保留一个', () {
    final model = TerminalSelectionViewModel(
      localName: '本机',
      verifiedPeers: [
        peer(),
        peer(name: '最新名称'),
        peer(id: otherId, online: false),
      ],
    );
    addTearDown(model.dispose);
    expect(model.peers.single.name, '最新名称');
    model.select(otherId);
    expect(model.isLocal, true);
  });
}
