import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/models/transfer_record.dart';
import '../../core/transfer/transfer_history_repository.dart';

enum HistoryFilter {
  all('全部'),
  incoming('接收'),
  outgoing('发送');

  const HistoryFilter(this.label);
  final String label;
}

/// 只查询本机会话历史，分页结果有界；清理按用户看到并确认的条目 ID 提交。
class TransferHistoryViewModel extends ChangeNotifier {
  TransferHistoryViewModel(this.repository) {
    _refresh();
    _subscription = repository.changes.listen((_) => _refresh());
  }
  final TransferHistoryRepository repository;
  late final StreamSubscription<void> _subscription;
  static const pageSize = 10;
  HistoryFilter filter = HistoryFilter.all;
  int page = 0;
  bool busy = false;
  bool _disposed = false;
  String? error;
  List<TransferRecord> _filtered = [];
  int get total => _filtered.length;
  int get pageCount => math.max(1, (total / pageSize).ceil());
  List<TransferRecord> get visible =>
      List.unmodifiable(_filtered.skip(page * pageSize).take(pageSize));
  Set<String> get clearableIds => _filtered
      .where((r) => r.result != TransferResult.active)
      .map((r) => r.id)
      .toSet();
  String? get warning => repository.warning;

  void _refresh() {
    if (_disposed) return;
    _filtered =
        repository.records
            .where(
              (r) => switch (filter) {
                HistoryFilter.all => true,
                HistoryFilter.incoming =>
                  r.direction == TransferDirection.incoming,
                HistoryFilter.outgoing =>
                  r.direction == TransferDirection.outgoing,
              },
            )
            .toList()
          ..sort((a, b) {
            final byTime = b.startedAt.compareTo(a.startedAt);
            return byTime == 0 ? b.id.compareTo(a.id) : byTime;
          });
    page = page.clamp(0, pageCount - 1);
    notifyListeners();
  }

  void select(HistoryFilter value) {
    filter = value;
    page = 0;
    _refresh();
  }

  void move(int value) {
    page = value.clamp(0, pageCount - 1);
    notifyListeners();
  }

  /// 通知定位用独立记录 ID，先清除方向筛选，再找到对应页；不按文件名猜测。
  bool reveal(String id) {
    filter = HistoryFilter.all;
    _refresh();
    final index = _filtered.indexWhere((r) => r.id == id);
    page = index < 0 ? 0 : index ~/ pageSize;
    notifyListeners();
    return index >= 0;
  }

  Future<void> clear(Set<String> confirmedIds) async {
    if (busy || _disposed) return;
    busy = true;
    error = null;
    notifyListeners();
    try {
      if (!await repository.removeFinished(Set.of(confirmedIds))) {
        error = '清理失败，原记录已保留，请重试';
      }
    } finally {
      busy = false;
      _refresh();
    }
  }

  Future<void> retrySave() async {
    if (busy || _disposed || !repository.canWrite) return;
    busy = true;
    error = null;
    notifyListeners();
    try {
      await repository.flush();
    } finally {
      busy = false;
      _refresh();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription.cancel());
    super.dispose();
  }
}
