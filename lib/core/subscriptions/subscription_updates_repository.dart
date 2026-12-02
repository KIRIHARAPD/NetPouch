import '../models/subscription_update.dart';
import '../ports/subscription_updates_store.dart';
import '../models/file_replacement.dart';

/// 更新意图先写盘后接收文件；按来源和共享身份限为一个新版任务，避免版本混用。
class SubscriptionUpdatesRepository {
  SubscriptionUpdatesRepository(this.store);
  final SubscriptionUpdatesStore store;
  static const maxUpdates = 8;
  Map<(String, String), SubscriptionUpdate> _updates = {};
  Future<void> _pending = Future.value();
  bool _restored = false;
  bool _closed = false;
  SubscriptionUpdate? find((String, String) key) => _updates[key];

  static void validate(List<SubscriptionUpdate> updates) {
    if (updates.length > maxUpdates ||
        updates.map((u) => u.key).toSet().length != updates.length) {
      throw const FormatException('新版另存任务重复或超过数量上限');
    }
  }

  Future<void> restore() async {
    if (_restored) return;
    final updates = await store.load();
    validate(updates);
    _updates = {for (final update in updates) update.key: update};
    _restored = true;
  }

  Future<void> add(SubscriptionUpdate update) => _change((next) {
    if (next.containsKey(update.key)) throw StateError('该文件已有新版另存任务');
    next[update.key] = update;
  });
  Future<void> remove(SubscriptionUpdate expected) => _change((next) {
    if (identical(next[expected.key], expected)) next.remove(expected.key);
  });

  /// 另选位置先记录用户新意图，之后迁移临时内容；中途退出仍能明确目标位置。
  Future<SubscriptionUpdate> moveDestination(
    SubscriptionUpdate expected,
    String destination,
  ) async {
    if (expected.replacement != null) throw StateError('覆盖任务不能直接迁移为另存任务');
    final replacement = SubscriptionUpdate(
      previous: expected.previous,
      file: expected.file,
      destination: destination,
      taskId: expected.taskId,
    );
    await _change((next) {
      if (!identical(next[expected.key], expected)) {
        throw StateError('新版另存任务已变化');
      }
      next[expected.key] = replacement;
    });
    return replacement;
  }

  /// 先保存即将提交的磁盘意图，重启只用它识别结果，不能据此自动再次覆盖。
  Future<SubscriptionUpdate> beginReplacement(
    SubscriptionUpdate expected,
    ReplacementApproval approval,
  ) async {
    final plan = expected.replacement;
    if (plan == null || plan.target != approval.path) {
      throw StateError('覆盖任务与确认目标不符');
    }
    final nextTask = SubscriptionUpdate(
      previous: expected.previous,
      file: expected.file,
      destination: expected.destination,
      taskId: expected.taskId,
      replacement: plan.beginning(approval),
    );
    await _change((next) {
      if (!identical(next[expected.key], expected)) throw StateError('覆盖任务已变化');
      next[expected.key] = nextTask;
    });
    return nextTask;
  }

  Future<void> _change(
    void Function(Map<(String, String), SubscriptionUpdate>) change,
  ) {
    if (_closed || !_restored) return Future.error(StateError('新版另存仓库未就绪'));
    final operation = _pending.then((_) async {
      final next = Map<(String, String), SubscriptionUpdate>.of(_updates);
      change(next);
      validate(next.values.toList());
      await store.save(next.values.toList());
      _updates = next;
    });
    _pending = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return operation;
  }

  Future<void> close() {
    _closed = true;
    return _pending;
  }
}
