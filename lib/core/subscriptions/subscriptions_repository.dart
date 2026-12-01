import 'dart:async';

import '../models/file_subscription.dart';
import '../ports/subscriptions_store.dart';

/// 串行提交订阅增删，保存成功后才发布新快照；来源失联不会删除记录。
class SubscriptionsRepository {
  SubscriptionsRepository({this._store});
  final SubscriptionsStore? _store;
  List<FileSubscription> _subscriptions = const [];
  final _changes = StreamController<List<FileSubscription>>.broadcast();
  Future<void> _pending = Future.value();
  Future<void>? _closing;
  bool _closed = false;

  static const maxSubscriptions = 10000;
  List<FileSubscription> get subscriptions => _subscriptions;
  Stream<List<FileSubscription>> get changes => _changes.stream;

  bool contains(String terminalId, String shareId) => _subscriptions.any(
    (subscription) => subscription.key == (terminalId, shareId),
  );

  Future<void> restore() => _enqueue(() async {
    final restored = await _store?.load() ?? <FileSubscription>[];
    _validate(restored);
    _publish(restored);
  });

  /// 重复订阅保留原始登记版本和创建时间，不静默覆盖为新版本。
  Future<void> add(FileSubscription subscription) => _enqueue(() async {
    if (contains(subscription.sourceTerminalId, subscription.file.shareId)) {
      return;
    }
    await _commit([..._subscriptions, subscription]);
  });

  /// 只撤销订阅关系，不操作来源文件，也不删除将来可能保存的本地副本。
  Future<void> remove(String terminalId, String shareId) => _enqueue(() async {
    final next = _subscriptions
        .where((s) => s.key != (terminalId, shareId))
        .toList();
    if (next.length != _subscriptions.length) await _commit(next);
  });

  void _validate(List<FileSubscription> subscriptions) {
    if (subscriptions.length > maxSubscriptions ||
        subscriptions.map((s) => s.key).toSet().length !=
            subscriptions.length) {
      throw const FormatException('订阅清单记录重复或超过数量上限');
    }
  }

  Future<void> _commit(List<FileSubscription> next) async {
    _validate(next);
    final snapshot = List<FileSubscription>.unmodifiable(next);
    await _store?.save(snapshot);
    _publish(snapshot);
  }

  void _publish(List<FileSubscription> next) {
    _subscriptions = List.unmodifiable(next);
    _changes.add(_subscriptions);
  }

  Future<void> _enqueue(Future<void> Function() action) {
    if (_closed) return Future.error(StateError('订阅仓库已关闭'));
    final operation = _pending.then((_) => action());
    // 写入失败不阻断后续重试，关闭时仍等已接收的操作结束。
    _pending = operation.catchError((Object error) {});
    return operation;
  }

  Future<void> close() {
    _closed = true;
    return _closing ??= () async {
      await _pending;
      // 已暂停的界面订阅不能阻止释放应用身份锁。
      unawaited(_changes.close());
    }();
  }
}
