import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/models/file_subscription.dart';
import '../../core/models/peer.dart';
import '../../core/protocol/shared_catalog.dart';
import 'remote_files_view_model.dart';

/// 核对结果不落盘，重启后重新确认，不能恢复出虚假的在线状态。
enum SubscriptionSourceStatus {
  shared,
  unavailable,
  checking,
  failed,
  withdrawn,
  changed;

  String? get label => switch (this) {
    shared => null,
    unavailable => '来源暂不可用',
    checking => '正在确认来源',
    failed => '无法确认共享状态',
    withdrawn => '来源已停止共享',
    changed => '来源有更新',
  };
}

class _SourceCheck {
  _SourceCheck(this.peer, SharedCatalogFetcher? fetch)
    : model = RemoteFilesViewModel(fetchCatalog: fetch);
  final Peer peer;
  RemoteFilesViewModel? model;
  Map<String, SharedFileMetadata>? files;
  Set<String> unavailable = {};
  final done = Completer<void>();
  bool finished = false;

  void dispose() {
    model?.dispose();
    model = null;
  }
}

/// 只查询已订阅且已核验的来源，同一来源共享一次清单请求。
/// 最多并行两个来源；换址、消失或取消订阅后使旧查询失效。
class SubscriptionSourcesViewModel extends ChangeNotifier {
  SubscriptionSourcesViewModel({this.fetchCatalog});
  final SharedCatalogFetcher? fetchCatalog;
  Map<String, Peer> _peers = {};
  Set<(String, String)> _keys = {};
  final _checks = <String, _SourceCheck>{};
  final _queue = <_SourceCheck>[];
  // 暂缓只针对当前订阅与当前新版，换版本后不能沿用旧选择，也不授权文件写入。
  final _deferred =
      <(String, String), (String, String, String, int, String?)>{};
  Map<(String, String), String> _subscribedVersions = {};
  int _active = 0;
  bool _disposed = false;

  SubscriptionSourceStatus status(FileSubscription subscription) {
    final check = _checks[subscription.sourceTerminalId];
    if (check == null) return SubscriptionSourceStatus.unavailable;
    if (!check.finished) return SubscriptionSourceStatus.checking;
    final files = check.files;
    if (files == null) return SubscriptionSourceStatus.failed;
    if (check.unavailable.contains(subscription.file.shareId)) {
      return SubscriptionSourceStatus.unavailable;
    }
    final file = files[subscription.file.shareId];
    if (file == null) return SubscriptionSourceStatus.withdrawn;
    return file.version == subscription.file.version
        ? SubscriptionSourceStatus.shared
        : SubscriptionSourceStatus.changed;
  }

  /// 只返回当前已核验且仍可用的新版资料，不让失联或迟到清单成为更新选择依据。
  /// 清单仅表示来源最近的状态，后续下载仍须重新核验版本、身份和摘要。
  SharedFileMetadata? latestUpdate(FileSubscription subscription) {
    if (_disposed ||
        _subscribedVersions[subscription.key] != subscription.file.version ||
        status(subscription) != SubscriptionSourceStatus.changed) {
      return null;
    }
    return _checks[subscription.sourceTerminalId]?.files?[subscription
        .file
        .shareId];
  }

  (String, String, String, int, String?) _fingerprint(
    FileSubscription subscription,
    SharedFileMetadata file,
  ) => (
    subscription.file.version,
    file.version,
    file.name,
    file.sizeBytes,
    file.contentSha256,
  );

  bool isUpdateDeferred(FileSubscription subscription) {
    final file = latestUpdate(subscription);
    return file != null &&
        _deferred[subscription.key] == _fingerprint(subscription, file);
  }

  /// 确认按钮必须提交仍在展示的那次结果；刷新、换址或撤销后拒绝旧弹窗的选择。
  /// 只在本次会话暂缓提醒，不修改订阅、基线、下载断点或磁盘文件。
  bool deferUpdate(
    FileSubscription subscription,
    SharedFileMetadata displayed,
  ) {
    if (!identical(latestUpdate(subscription), displayed)) return false;
    _deferred[subscription.key] = _fingerprint(subscription, displayed);
    notifyListeners();
    return true;
  }

  /// 只在地址或订阅集合变化时重读，来源改名不会重复联网。
  void update({
    required List<Peer> peers,
    required List<FileSubscription> subscriptions,
  }) {
    if (_disposed) return;
    final nextKeys = subscriptions.map((s) => s.key).toSet();
    _subscribedVersions = {
      for (final s in subscriptions) s.key: s.file.version,
    };
    _deferred.removeWhere((key, value) => _subscribedVersions[key] != value.$1);
    final ids = nextKeys.map((key) => key.$1).toSet();
    final nextPeers = {
      for (final peer in peers)
        if (ids.contains(peer.terminalId) &&
            peer.isOnline &&
            peer.addresses.isNotEmpty)
          peer.terminalId: peer,
    };
    for (final id
        in _peers.keys.where((id) => !nextPeers.containsKey(id)).toList()) {
      _checks.remove(id)?.dispose();
    }
    final previous = _peers;
    _peers = nextPeers;
    final changedKeys = {
      ..._keys.difference(nextKeys),
      ...nextKeys.difference(_keys),
    };
    final changedSources = changedKeys.map((key) => key.$1).toSet();
    _keys = nextKeys;
    for (final entry in nextPeers.entries) {
      if (!listEquals(previous[entry.key]?.addresses, entry.value.addresses) ||
          changedSources.contains(entry.key)) {
        _schedule(entry.value);
      }
    }
    _discardStaleQueue();
    notifyListeners();
    _drain();
  }

  /// 进行中的核对合并，已完成或失败的来源允许手动刷新。
  Future<void> refresh() {
    if (_disposed) return Future.value();
    final pending = <Future<void>>[];
    for (final peer in _peers.values) {
      final old = _checks[peer.terminalId];
      final check = old != null && !old.finished ? old : _schedule(peer);
      pending.add(check.done.future);
    }
    notifyListeners();
    _drain();
    return Future.wait(pending);
  }

  _SourceCheck _schedule(Peer peer) {
    final check = _SourceCheck(peer, fetchCatalog);
    _checks[peer.terminalId]?.dispose();
    _checks[peer.terminalId] = check;
    _queue.add(check);
    return check;
  }

  bool _current(_SourceCheck check) =>
      !_disposed && identical(_checks[check.peer.terminalId], check);

  void _discardStaleQueue() {
    _queue.removeWhere((check) {
      if (_current(check)) return false;
      check.done.complete();
      return true;
    });
  }

  void _drain() {
    while (!_disposed && _active < 2 && _queue.isNotEmpty) {
      final check = _queue.removeAt(0);
      if (!_current(check)) {
        check.done.complete();
        continue;
      }
      _active++;
      unawaited(_read(check));
    }
  }

  Future<void> _read(_SourceCheck check) async {
    final model = check.model!;
    try {
      // 复用已有客户端的身份核对、候选上限、超时和迟到结果隔离。
      await model.show(check.peer);
      final catalog = model.catalog;
      if (_current(check) && catalog != null) {
        // 仅保留已订阅文件的展示资料，不长期缓存每个来源的完整清单。
        check.files = {
          for (final file in catalog.files)
            if (_keys.contains((check.peer.terminalId, file.shareId)))
              file.shareId: file,
        };
        check.unavailable = {
          for (final file in catalog.files)
            if (!file.available &&
                _keys.contains((check.peer.terminalId, file.shareId)))
              file.shareId,
        };
      }
    } finally {
      check.dispose();
      _active--;
      check.finished = true;
      if (_current(check)) notifyListeners();
      check.done.complete();
      _drain();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final check in _checks.values) {
      check.dispose();
    }
    _checks.clear();
    _deferred.clear();
    _subscribedVersions.clear();
    _discardStaleQueue();
    // 已开始请求由客户端超时释放，完成后不再通知已销毁的界面。
    super.dispose();
  }
}
