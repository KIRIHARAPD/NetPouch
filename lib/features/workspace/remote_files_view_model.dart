import 'package:flutter/foundation.dart';

import '../../core/models/peer.dart';
import '../../core/models/peer_address.dart';
import '../../core/protocol/shared_catalog.dart';
import '../../core/protocol/shared_catalog_client.dart';
import '../../core/protocol/terminal_metadata.dart';

typedef SharedCatalogFetcher = Future<SharedCatalog> Function(
  PeerAddress address, {
  required String expectedTerminalId,
});

/// 管理选中终端的清单请求，切换、换址和销毁都会使旧请求结果失效。
/// 不把请求失败当作空清单或设备离线，也不在此处建立订阅或下载任务。
class RemoteFilesViewModel extends ChangeNotifier {
  RemoteFilesViewModel({SharedCatalogFetcher? fetchCatalog})
    : _fetchCatalog = fetchCatalog ?? SharedCatalogClient().fetch;
  final SharedCatalogFetcher _fetchCatalog;
  Peer? _peer;
  Object? _round;
  Future<void>? _pending;
  bool _disposed = false;
  bool _loading = false;
  SharedCatalog? _catalog;
  String? _error;

  bool get loading => _loading;
  SharedCatalog? get catalog => _catalog;
  String? get error => _error;

  Future<void> show(Peer? peer) {
    if (_disposed) return Future.value();
    final previous = _peer;
    _peer = peer;
    if (previous?.terminalId == peer?.terminalId &&
        listEquals(previous?.addresses, peer?.addresses)) {
      return _pending ?? Future.value();
    }
    return _start();
  }

  /// 正在加载时合并手动刷新；失败后允许重试，不使用旧清单冒充新数据。
  Future<void> refresh() {
    if (_disposed) return Future.value();
    if (_loading) return _pending ?? Future.value();
    return _start();
  }

  Future<void> _start() {
    final round = Object();
    _round = round;
    _catalog = null;
    _error = null;
    final peer = _peer;
    _loading = peer != null;
    notifyListeners();
    if (peer == null) return _pending = Future.value();
    return _pending = _read(peer, round);
  }

  bool _current(Object round) => !_disposed && identical(_round, round);

  Future<void> _read(Peer peer, Object round) async {
    try {
      // 候选来自已核验快照，仍设次数上限，单地址失败再尝试下一个。
      for (final address in peer.addresses.take(8)) {
        try {
          final catalog = await _fetchCatalog(
            address,
            expectedTerminalId: peer.terminalId,
          );
          if (!_current(round)) return;
          if (catalog.terminalId != peer.terminalId ||
              catalog.protocolVersion !=
                  TerminalMetadata.currentProtocolVersion) {
            throw const SharedCatalogException('共享清单身份或版本不匹配');
          }
          _catalog = catalog;
          return;
        } catch (_) {
          if (!_current(round)) return;
        }
      }
      if (_current(round)) _error = '无法读取对方共享清单，请重试';
    } finally {
      if (_current(round)) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _round = null;
    // 每次 HTTP 请求有独立超时和关闭逻辑，销毁后仅忽略迟到结果。
    super.dispose();
  }
}
