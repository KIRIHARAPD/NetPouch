import 'dart:async';
import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../models/transfer_record.dart';
import '../models/terminal_identity.dart';
import '../ports/transfer_history_store.dart';

/// 非阻塞的历史记录器，写入串行并合并快照，至多一项写入和一份待保存状态。
/// 达到上限不删旧记录，损坏存储只读保留；记录丢失风险不转化为传输失败。
class TransferHistoryRepository {
  TransferHistoryRepository({
    required this.store,
    required this.localTerminalId,
    this.maxRecords = 10000,
    this.maxBytes = 16 * 1024 * 1024,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (!TerminalIdentity.isValidId(localTerminalId) ||
        maxRecords < 1 ||
        maxRecords > 10000 ||
        maxBytes < 1024 ||
        maxBytes > 16 * 1024 * 1024) {
      throw ArgumentError('传输历史配置无效');
    }
  }
  final TransferHistoryStore store;
  final String localTerminalId;
  final int maxRecords, maxBytes;
  final DateTime Function() _clock;
  final _records = <String, TransferRecord>{};
  final _reserved = <String, int>{};
  final _notes =
      <(String, String, String, String, TransferActivity, String?), String>{};
  bool _closeRequested = false;
  bool _ready = false,
      _readOnly = false,
      _closed = false,
      _dirty = false,
      _limited = false,
      _saveFailed = false;
  int _budget = 32;
  Future<void>? _writer;
  Future<void>? _closing;
  final _changes = StreamController<void>.broadcast();
  _HistoryRemoval? _removal;
  Stream<void> get changes => _changes.stream;
  bool get canWrite => _ready && !_readOnly && !_closed && !_closeRequested;
  bool get saveFailed => _saveFailed;
  bool get isSaving => _writer != null;
  List<TransferRecord> get records => List.unmodifiable(_records.values);
  bool get hasUnsavedChanges => _dirty;
  String? get warning => _readOnly
      ? '无法读取传输历史，原记录已保留，本次不保存新历史'
      : _limited
      ? '传输历史已达容量上限，已有记录保留，新记录暂停保存'
      : _saveFailed
      ? '传输历史保存失败，记录暂留内存，传输结果不受影响'
      : null;

  Future<void> restore() async {
    if (_ready) return;
    try {
      final records = await store.load();
      if (records.length > maxRecords ||
          records.map((r) => r.id).toSet().length != records.length ||
          records.any((r) => r.localTerminalId != localTerminalId)) {
        throw const FormatException('传输历史身份或数量无效');
      }
      for (final original in records) {
        // 未落盘的结束不能根据文件或旧进度猜测，恢复时保留计数不完整的标记。
        final record = original.result == TransferResult.active
            ? original.finish(
                result: TransferResult.interrupted,
                bytes: original.observedBytes,
                issued: original.requestIssued,
                completeCounters: false,
              )
            : original;
        _records[record.id] = record;
        _reserved[record.id] = _cost(record);
        _budget += _reserved[record.id]!;
        _indexNote(record);
        if (!identical(record, original)) _dirty = true;
      }
      _ready = true;
      _limited = _records.length >= maxRecords || _budget >= maxBytes;
      if (_dirty) _schedule();
    } catch (_) {
      _readOnly = true;
      _ready = true;
      _records.clear();
      _reserved.clear();
      _notes.clear();
    }
    _notify();
  }

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }

  /// 只清理由确认快照指定的已结束条目，保存成功后才从内存移除。
  /// 与传输共用唯一写入器；等待期间新增或结束的记录不会被扩大清理范围。
  Future<bool> removeFinished(Set<String> ids) {
    if (!canWrite || _removal != null) return Future.value(false);
    final selected = ids.where((id) {
      final record = _records[id];
      return record != null && record.result != TransferResult.active;
    }).toSet();
    if (selected.isEmpty) return Future.value(true);
    final removal = _HistoryRemoval(selected);
    _removal = removal;
    _dirty = true;
    _schedule();
    _notify();
    return removal.done.future;
  }

  int _cost(TransferRecord record) =>
      utf8.encode(jsonEncode(record.toJson())).length + 512;
  (String, String, String, String, TransferActivity, String?) _noteKey(
    TransferRecord r,
  ) => (r.taskId, r.providerId, r.shareId, r.version, r.activity, r.localPath);
  void _indexNote(TransferRecord r) {
    if ([
          TransferResult.saved,
          TransferResult.recovered,
          TransferResult.cancelled,
        ].contains(r.result) &&
        r.activity != TransferActivity.request) {
      _notes[_noteKey(r)] = r.id;
    }
  }

  HistoryOperation? start({
    required String taskId,
    required String providerId,
    required String? requesterId,
    required String shareId,
    required String version,
    required String name,
    required int fileSize,
    required TransferDirection direction,
    TransferActivity activity = TransferActivity.request,
    String? attemptId,
    String? requestedVersion,
    String? localPath,
    bool rangeRequested = false,
    int? rangeStart,
    int? rangeEnd,
  }) {
    if (!_ready || _readOnly || _closed || _closeRequested) return null;
    try {
      final record = TransferRecord(
        id: const Uuid().v4(),
        taskId: taskId,
        localTerminalId: localTerminalId,
        providerId: providerId,
        requesterId: requesterId,
        shareId: shareId,
        version: version,
        name: name,
        fileSize: fileSize,
        direction: direction,
        activity: activity,
        startedAt: _clock().toUtc(),
        attemptId: attemptId,
        requestedVersion: requestedVersion,
        localPath: localPath,
        rangeRequested: rangeRequested,
        rangeStart: rangeStart,
        rangeEnd: rangeEnd,
      );
      final cost = _cost(record);
      if (_records.length >= maxRecords || _budget + cost > maxBytes) {
        _limited = true;
        _notify();
        return null;
      }
      _records[record.id] = record;
      _reserved[record.id] = cost;
      _budget += cost;
      _dirty = true;
      _schedule();
      _notify();
      return HistoryOperation._(this, record);
    } catch (_) {
      _saveFailed = true;
      _notify();
      return null;
    }
  }

  /// 恢复或位置登记可以多次重试，同一任务的相同成功动作只补记一次。
  void note({
    required String taskId,
    required String providerId,
    required String shareId,
    required String version,
    required String name,
    required int fileSize,
    required TransferActivity activity,
    required TransferResult result,
    String? localPath,
  }) {
    if (_notes.containsKey((
      taskId,
      providerId,
      shareId,
      version,
      activity,
      localPath,
    ))) {
      return;
    }
    start(
      taskId: taskId,
      providerId: providerId,
      requesterId: localTerminalId,
      shareId: shareId,
      version: version,
      name: name,
      fileSize: fileSize,
      direction: TransferDirection.incoming,
      activity: activity,
      localPath: localPath,
    )?.finish(result);
  }

  void _finish(
    HistoryOperation operation,
    TransferResult result,
    TransferFailure? failure,
  ) {
    if (_closed ||
        _closeRequested ||
        !_records.containsKey(operation.record.id)) {
      return;
    }
    try {
      final next = operation.record.finish(
        result: result,
        bytes: operation.observedBytes,
        issued: operation.requestIssued,
        at: _clock().toUtc(),
        elapsed: operation.elapsed.elapsedMicroseconds,
        status: operation.httpStatus,
        failure: failure,
      );
      if (utf8.encode(jsonEncode(next.toJson())).length + 1 >
          _reserved[next.id]!) {
        _limited = true;
        _notify();
        return;
      }
      _records[next.id] = next;
      _indexNote(next);
      _dirty = true;
      _schedule();
      _notify();
    } catch (_) {
      _saveFailed = true;
      _notify();
    }
  }

  void _schedule() {
    if (_writer != null || _closed || _readOnly || !_dirty) return;
    final done = Completer<void>();
    _writer = done.future;
    unawaited(() async {
      try {
        while (_dirty) {
          _dirty = false;
          final removal = _removal;
          final snapshot = records
              .where((r) => !(removal?.ids.contains(r.id) ?? false))
              .toList();
          try {
            await store.save(snapshot);
            _saveFailed = false;
            if (removal != null) {
              for (final id in removal.ids) {
                _records.remove(id);
                _budget -= _reserved.remove(id) ?? 0;
              }
              _notes.clear();
              for (final r in _records.values) {
                _indexNote(r);
              }
              _limited = _records.length >= maxRecords || _budget >= maxBytes;
              _removal = null;
              removal.done.complete(true);
            }
            _notify();
          } catch (_) {
            _dirty = true;
            _saveFailed = true;
            // 清理失败保留原条目，下次普通补写不会暗中重试删除。
            final failedRemoval = _removal;
            _removal = null;
            failedRemoval?.done.complete(false);
            _notify();
            break;
          }
        }
      } finally {
        _writer = null;
        _notify();
        done.complete();
      }
    }());
  }

  Future<void> flush() async {
    await _writer;
    if (_dirty && !_readOnly && !_closed) {
      _schedule();
      await _writer;
    }
  }

  Future<void> close() {
    _closeRequested = true;
    return _closing ??= () async {
      await flush();
      _closed = true;
      unawaited(_changes.close());
    }();
  }
}

class _HistoryRemoval {
  _HistoryRemoval(this.ids);
  final Set<String> ids;
  final done = Completer<bool>();
}

/// 只在内存累计本次新字节，结束时一次更新；进程中断时不会把初始零计数冒充准确总量。
class HistoryOperation {
  HistoryOperation._(this.repository, this.record);
  final TransferHistoryRepository repository;
  final TransferRecord record;
  final elapsed = Stopwatch()..start();
  int observedBytes = 0;
  bool requestIssued = false;
  int? httpStatus;
  bool _finished = false;
  void finish(TransferResult result, {TransferFailure? failure}) {
    if (_finished) return;
    _finished = true;
    elapsed.stop();
    repository._finish(this, result, failure);
  }
}
