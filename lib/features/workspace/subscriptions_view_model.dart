import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/models/file_subscription.dart';
import '../../core/models/peer.dart';
import '../../core/protocol/shared_catalog.dart';
import '../../core/subscriptions/subscriptions_repository.dart';

/// 将订阅仓库变更转为界面通知，统一管理保存状态与中文错误。
/// 用户点击时捕获来源和文件，切换终端不会把进行中的订阅接到新终端。
class SubscriptionsViewModel extends ChangeNotifier {
  SubscriptionsViewModel({
    required SubscriptionsRepository repository,
    DateTime Function()? clock,
  }) : _repository = repository,
       _clock = clock ?? DateTime.now {
    _changes = repository.changes.listen((_) {
      if (!_disposed) notifyListeners();
    });
  }

  final SubscriptionsRepository _repository;
  final DateTime Function() _clock;
  late final StreamSubscription<List<FileSubscription>> _changes;
  bool _saving = false;
  bool _disposed = false;
  String? _error;

  List<FileSubscription> get subscriptions => _repository.subscriptions;
  bool get saving => _saving;
  String? get error => _error;
  bool contains(String terminalId, String shareId) =>
      _repository.contains(terminalId, shareId);

  Future<void> subscribe(Peer peer, SharedFileMetadata file) => _save(
    () => _repository.add(
      FileSubscription(
        sourceTerminalId: peer.terminalId,
        sourceName: peer.name,
        sourcePlatform: peer.platform,
        file: file,
        createdAt: _clock(),
      ),
    ),
  );

  Future<void> unsubscribe(FileSubscription subscription) => _save(
    () => _repository.remove(
      subscription.sourceTerminalId,
      subscription.file.shareId,
    ),
  );

  Future<void> _save(Future<void> Function() operation) async {
    if (_saving || _disposed) return;
    _saving = true;
    _error = null;
    notifyListeners();
    try {
      await operation();
    } on Exception {
      if (!_disposed) _error = '无法保存订阅清单，请重试';
    } finally {
      _saving = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_changes.cancel());
    // 仓库由会话持有，页面销毁不取消已经提交的持久化写入。
    super.dispose();
  }
}
