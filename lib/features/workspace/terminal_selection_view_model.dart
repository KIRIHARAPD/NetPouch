import 'package:flutter/foundation.dart';

import '../../core/models/peer.dart';

/// 管理当前浏览的终端，身份只由完整 ID 决定，名称和 IP 都可变化。
/// 只接收运行时已核验的快照，不负责发现、网络请求或判定离线。
class TerminalSelectionViewModel extends ChangeNotifier {
  TerminalSelectionViewModel({
    required String localName,
    String? localTerminalId,
    Iterable<Peer> verifiedPeers = const [],
  }) {
    update(
      localName: localName,
      localTerminalId: localTerminalId,
      verifiedPeers: verifiedPeers,
    );
  }

  late String _localName;
  List<Peer> _peers = const [];
  String? _selectedId;

  String get localName => _localName;
  List<Peer> get peers => _peers;

  /// null 表示本机，避免用易变的名称或地址充当本机标记。
  String? get selectedId => _selectedId;
  Peer? get selectedPeer {
    for (final peer in _peers) {
      if (peer.terminalId == _selectedId) return peer;
    }
    return null;
  }

  bool get isLocal => _selectedId == null;

  /// 新快照替换旧地址；仍存在的选择保留，消失的选择回到本机。
  /// 回退只表示当前无法浏览，不意味着已确认对方离线。
  void update({
    required String localName,
    String? localTerminalId,
    required Iterable<Peer> verifiedPeers,
  }) {
    _localName = localName;
    final byId = <String, Peer>{
      for (final peer in verifiedPeers)
        if (peer.terminalId != localTerminalId &&
            peer.isOnline &&
            peer.addresses.isNotEmpty)
          peer.terminalId: peer,
    };
    _peers = List.unmodifiable(byId.values);
    if (_selectedId != null && !byId.containsKey(_selectedId)) {
      _selectedId = null;
    }
    notifyListeners();
  }

  /// 忽略已失效面板传来的选择，防止记录消失后切入旧终端。
  void select(String? terminalId) {
    if (_selectedId == terminalId) return;
    if (terminalId != null && !_peers.any((p) => p.terminalId == terminalId)) {
      return;
    }
    _selectedId = terminalId;
    notifyListeners();
  }
}
