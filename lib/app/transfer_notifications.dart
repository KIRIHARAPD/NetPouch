import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/models/transfer_record.dart';
import '../core/ports/notification_host.dart';
import '../core/transfer/transfer_history_repository.dart';
import '../features/settings/notification_settings.dart';

typedef _Task = (String, String, String, String, TransferDirection, String?);

/// 只观察本次会话的真实结束变化，不回放历史；通知失败不能阻塞或改写传输结果。
/// 同时只提交一条，30 秒限频，任务同类结果 5 分钟去重，最多 16 项延后失败判断。
class TransferNotifications extends ChangeNotifier {
  TransferNotifications({
    required this.history,
    required this.settings,
    required this.host,
    Duration Function()? elapsed,
  }) {
    _elapsed = elapsed ?? (() => _clock.elapsed);
  }
  final TransferHistoryRepository history;
  final NotificationSettings settings;
  final NotificationHost host;
  final _clock = Stopwatch()..start();
  late final Duration Function() _elapsed;
  final _seen = <String, TransferResult>{};
  final _pending = <_Task, Timer>{};
  final _notified = <(_Task, String), Duration>{};
  final _authorized = <String>{};
  StreamSubscription<void>? _historyEvents;
  StreamSubscription<NoticeEvent>? _hostEvents;
  Future<void>? _sending, _closing;
  Duration? _last;
  bool _stopped = false;
  bool available = false;
  String? warning, selectedRecordId;
  int selection = 0;
  _Task _key(TransferRecord r) => (
    r.taskId,
    r.providerId,
    r.shareId,
    r.version,
    r.direction,
    r.requesterId,
  );
  bool get _enabled =>
      !_stopped && available && settings.enabled && !settings.saving;

  Future<void> start() async {
    try {
      available = await host.initialize();
    } catch (_) {
      available = false;
    }
    if (_stopped) return;
    for (final r in history.records) {
      _seen[r.id] = r.result;
    }
    _hostEvents = host.events.listen(_event);
    _historyEvents = history.changes.listen((_) => _scan());
    settings.addListener(_settingsChanged);
  }

  void _settingsChanged() {
    // 开关切换和保存期间结束的任务不补发，授权只作用于之后的变化。
    _seen.clear();
    for (final record in history.records) {
      _seen[record.id] = record.result;
    }
    if (!_enabled) {
      for (final timer in _pending.values) {
        timer.cancel();
      }
      _pending.clear();
      _authorized.clear();
      unawaited(_clear());
    }
    notifyListeners();
  }

  void _event(NoticeEvent event) {
    if (_stopped) return;
    if (event.unavailable) {
      available = false;
      _settingsChanged();
      return;
    }
    final id = event.id;
    if (id == null || !_authorized.remove(id)) return;
    if (event.clicked && _enabled) {
      selectedRecordId = id;
      selection++;
      notifyListeners();
    }
  }

  void _scan() {
    if (_stopped) return;
    final records = history.records;
    final ids = records.map((r) => r.id).toSet();
    _seen.removeWhere((id, _) => !ids.contains(id));
    for (final r in records) {
      final previous = _seen[r.id];
      _seen[r.id] = r.result;
      if (previous == r.result) continue;
      final key = _key(r);
      if (r.result == TransferResult.active ||
          r.result == TransferResult.saved ||
          r.result == TransferResult.cancelled ||
          r.result == TransferResult.sent) {
        _pending.remove(key)?.cancel();
      }
      if (!_enabled) continue;
      if (r.isFileSaved ||
          (r.direction == TransferDirection.outgoing &&
              r.result == TransferResult.sent)) {
        _offer(r, '完成');
      } else if ([
            TransferResult.failed,
            TransferResult.paused,
          ].contains(r.result) &&
          r.failure != TransferFailure.stopped) {
        _pending.remove(key)?.cancel();
        if (_pending.length >= 16) continue;
        _pending[key] = Timer(const Duration(seconds: 3), () {
          _pending.remove(key);
          final current = history.records
              .where((record) => _key(record) == key)
              .toList();
          final latest = current.isEmpty ? null : current.last;
          if (latest != null &&
              [
                TransferResult.failed,
                TransferResult.paused,
              ].contains(latest.result) &&
              !current.any(
                (record) =>
                    record.result == TransferResult.active ||
                    record.isFileSaved,
              ) &&
              current.any((record) => record.id == r.id)) {
            _offer(
              latest,
              latest.result == TransferResult.paused ? '暂停' : '失败',
            );
          }
        });
      }
    }
  }

  void _offer(TransferRecord record, String kind) {
    if (!_enabled || _sending != null) return;
    final now = _elapsed();
    final previous = _notified[(_key(record), kind)];
    if ((_last != null && now - _last! < const Duration(seconds: 30)) ||
        (previous != null && now - previous < const Duration(minutes: 5))) {
      return;
    }
    _sending = Future<void>.microtask(() => _send(record, kind, now))
        .whenComplete(() {
          _sending = null;
        });
  }

  Future<void> _clear() async {
    try {
      await host.clear();
    } catch (_) {}
  }

  Future<NoticeDelivery> _deliver(String id, String title, String body) async {
    try {
      return await host.show(id, title, body);
    } catch (_) {
      return NoticeDelivery.failed;
    }
  }

  Future<void> _send(TransferRecord record, String kind, Duration now) async {
    if (!_enabled) return;
    final title = kind == '完成'
        ? (record.direction == TransferDirection.outgoing
              ? (record.rangeRequested ? '文件区段已发送' : '文件数据已发送')
              : '文件已保存')
        : kind == '暂停'
        ? '下载已暂停'
        : '传输未完成';
    _authorized.add(record.id);
    final result = await _deliver(
      record.id,
      title,
      String.fromCharCodes(record.name.runes.take(160)),
    );
    if (!_enabled) {
      _authorized.remove(record.id);
      await _clear();
      return;
    }
    if (result == NoticeDelivery.shown) {
      _last = now;
      if (_notified.length >= 256) _notified.remove(_notified.keys.first);
      _notified[(_key(record), kind)] = now;
      warning = null;
    } else {
      _authorized.remove(record.id);
      if (result == NoticeDelivery.failed) warning = '系统通知发送失败，传输结果不受影响';
      if (result == NoticeDelivery.unavailable) available = false;
    }
    notifyListeners();
  }

  Future<void> close() => _closing ??= () async {
    _stopped = true;
    for (final timer in _pending.values) {
      timer.cancel();
    }
    _pending.clear();
    settings.removeListener(_settingsChanged);
    await _historyEvents?.cancel();
    await _hostEvents?.cancel();
    final sending = _sending;
    if (sending != null) await sending;
    await _clear();
    host.dispose();
    await settings.close();
    super.dispose();
  }();
}
