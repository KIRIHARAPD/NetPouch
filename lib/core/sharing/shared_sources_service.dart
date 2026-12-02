import 'dart:async';

import '../models/shared_file.dart';
import '../models/source_file_snapshot.dart';
import '../protocol/shared_catalog.dart';
import '../ports/source_file_watcher.dart';
import 'shared_files_repository.dart';
import 'shared_source_inspector.dart';

enum SharedSourceStatus {
  checking('正在检查'),
  ready('检查通过'),
  unavailable('源文件不可用'),
  changed('文件已变化，请重试'),
  saveFailed('无法保存检查结果');

  const SharedSourceStatus(this.label);
  final String label;
}

class _Check {
  _Check(this.id, this.token);
  final String id;
  final Object token;
  final cancellation = SourceInspectionCancellation();
  final done = Completer<void>();
  SharedSourceStatus status = SharedSourceStatus.checking;
  bool invalidated = false;
}

class _CheckWaiter {
  _CheckWaiter(this.token);
  final Object token;
  final done = Completer<void>();
}

/// 应用级源文件检查调度；最多并行两个文件，同一登记合并进行中的检查。
/// 状态不落盘，启动必须重新检查；摘要保存成功后才标为可用。
class SharedSourcesService {
  SharedSourcesService({
    required this.repository,
    required this.inspector,
    this.watcher,
    this.debounce = const Duration(milliseconds: 250),
  }) {
    if (debounce < Duration.zero) throw ArgumentError('文件变化合并间隔不能为负数');
  }
  final SharedFilesRepository repository;
  final SharedSourceInspector inspector;
  final SourceFileWatcher? watcher;
  final Duration debounce;
  final _checks = <String, _Check>{};
  final _queue = <_Check>[];
  final _active = <_Check>{};
  final _dirty = <String>{};
  final _debounced = <String>{};
  final _waiters = <String, _CheckWaiter>{};
  Timer? _changeTimer;
  StreamSubscription<Set<String>>? _watchChanges;
  final _changes =
      StreamController<Map<String, SharedSourceStatus>>.broadcast();
  StreamSubscription<List<SharedFile>>? _repositoryChanges;
  bool _closed = false;
  Future<void>? _closing;
  bool get isClosed => _closed;
  SharedSourceStatus? statusOf(String shareId) =>
      identical(_checks[shareId]?.token, repository.registrationToken(shareId))
      ? _checks[shareId]?.status
      : null;

  /// 每次重新检查产生新代次，旧发送即使稍后再次看到 ready 也不能继续使用旧授权。
  Object? readToken(String shareId) =>
      !_closed &&
          statusOf(shareId) == SharedSourceStatus.ready &&
          !(_checks[shareId]?.invalidated ?? true)
      ? _checks[shareId]
      : null;

  Map<String, SharedSourceStatus> get snapshot => Map.unmodifiable({
    for (final entry in _checks.entries) entry.key: entry.value.status,
  });
  Stream<Map<String, SharedSourceStatus>> get changes => _changes.stream;

  /// 失效记录保留身份并显式标为不可用，避免订阅方将其误认为主动停止共享。
  List<SharedFileMetadata> get catalogFiles => [
    for (final file in repository.files)
      SharedFileMetadata.fromLocal(
        file,
        available:
            !_closed &&
            _checks[file.shareId]?.status == SharedSourceStatus.ready &&
            identical(
              _checks[file.shareId]?.token,
              repository.registrationToken(file.shareId!),
            ),
      ),
  ];

  void start() {
    if (_closed) throw StateError('源文件检查服务已关闭');
    if (_repositoryChanges != null) return;
    _watchChanges = watcher?.changes.listen(
      _changed,
      onError: (Object _, StackTrace _) =>
          _changed(repository.files.map((file) => file.shareId!).toSet()),
    );
    _repositoryChanges = repository.changes.listen((_) => _sync());
    _sync();
  }

  void _sync() {
    if (_closed) return;
    watcher?.update({
      for (final file in repository.files) file.shareId!: file.path,
    });
    for (final id in _checks.keys.toList()) {
      if (!identical(_checks[id]!.token, repository.registrationToken(id))) {
        _checks.remove(id)!.cancellation.cancel();
        _dirty.remove(id);
        _debounced.remove(id);
      }
    }
    for (final file in repository.files) {
      final id = file.shareId!;
      if (!_checks.containsKey(id)) _schedule(id);
    }
    _discardStale();
    _emit();
    _drain();
    _finishWaiters();
  }

  void _changed(Set<String> ids) {
    if (_closed) return;
    var statusChanged = false;
    for (final id in ids) {
      final check = _checks[id];
      if (check == null ||
          !identical(check.token, repository.registrationToken(id))) {
        continue;
      }
      statusChanged = statusChanged || !check.invalidated;
      check.invalidated = true;
      check.cancellation.cancel();
      check.status = SharedSourceStatus.checking;
      _dirty.add(id);
      _debounced.remove(id);
    }
    if (_dirty.isEmpty) return;
    _discardStale();
    if (statusChanged) _emit();
    // 固定窗口合并事件，不让持续写入的一个文件无限推迟其他文件的检查。
    _changeTimer ??= Timer(debounce, () {
      _changeTimer = null;
      _debounced.addAll(_dirty);
      _scheduleChanges();
      _emit();
      _drain();
      _finishWaiters();
    });
  }

  void _scheduleChanges() {
    if (_closed) return;
    for (final id in _debounced.toList()) {
      if (_active.any((check) => check.id == id)) continue;
      _debounced.remove(id);
      _dirty.remove(id);
      if (repository.registrationToken(id) != null) _schedule(id);
    }
  }

  void _finishWaiters() {
    for (final entry in _waiters.entries.toList()) {
      final check = _checks[entry.key];
      final stale =
          _closed ||
          !identical(
            entry.value.token,
            repository.registrationToken(entry.key),
          );
      if (stale ||
          (check != null &&
              check.done.isCompleted &&
              !check.invalidated &&
              !_dirty.contains(entry.key))) {
        _waiters.remove(entry.key);
        entry.value.done.complete();
      }
    }
  }

  Future<void> refresh() {
    if (_closed) return Future.error(StateError('源文件检查服务已关闭'));
    start();
    final pending = <Future<void>>[];
    for (final file in repository.files) {
      final id = file.shareId!;
      final old = _checks[id];
      if (_dirty.contains(id)) {
        _debounced.add(id);
      } else if (old == null || old.done.isCompleted) {
        _schedule(id);
      }
      final token = repository.registrationToken(id)!;
      final previous = _waiters[id];
      if (previous != null && !identical(previous.token, token)) {
        previous.done.complete();
        _waiters.remove(id);
      }
      final waiter = _waiters.putIfAbsent(id, () => _CheckWaiter(token));
      pending.add(waiter.done.future);
    }
    _scheduleChanges();
    _emit();
    _drain();
    _finishWaiters();
    return Future.wait(pending);
  }

  _Check _schedule(String id) {
    _checks[id]?.cancellation.cancel();
    final check = _Check(id, repository.registrationToken(id)!);
    _checks[id] = check;
    _queue.add(check);
    return check;
  }

  bool _current(_Check check) =>
      !_closed &&
      !check.invalidated &&
      identical(_checks[check.id], check) &&
      identical(check.token, repository.registrationToken(check.id));

  void _discardStale() {
    _queue.removeWhere((check) {
      if (_current(check)) return false;
      check.done.complete();
      return true;
    });
  }

  void _drain() {
    while (!_closed && _active.length < 2 && _queue.isNotEmpty) {
      final index = _queue.indexWhere(
        (check) => !_active.any((active) => active.id == check.id),
      );
      if (index < 0) break;
      final check = _queue.removeAt(index);
      if (!_current(check)) {
        check.done.complete();
        continue;
      }
      _active.add(check);
      unawaited(_read(check));
    }
  }

  Future<void> _read(_Check check) async {
    var saving = false;
    try {
      final result = await inspector.inspect(
        check.id,
        cancellation: check.cancellation,
      );
      if (!_current(check)) return;
      saving = true;
      await repository.applyInspection(
        result,
        check.token,
        isCurrent: () => _current(check),
      );
      if (_current(check)) check.status = SharedSourceStatus.ready;
    } catch (error) {
      if (_current(check)) {
        check.status = saving
            ? SharedSourceStatus.saveFailed
            : error is SourceFileInspectionException &&
                  error.issue == SourceFileIssue.changedDuringRead
            ? SharedSourceStatus.changed
            : SharedSourceStatus.unavailable;
      }
    } finally {
      _active.remove(check);
      _scheduleChanges();
      if (!_closed) _emit();
      check.done.complete();
      _drain();
      _finishWaiters();
    }
  }

  void _emit() => _changes.add(snapshot);

  Future<void> close() {
    _closed = true;
    _changeTimer?.cancel();
    for (final check in _checks.values) {
      check.cancellation.cancel();
    }
    _discardStale();
    _finishWaiters();
    return _closing ??= () async {
      await _watchChanges?.cancel();
      await watcher?.close();
      await _repositoryChanges?.cancel();
      // 等已开始的检查及持久化结束后，应用才能释放身份目录锁。
      await Future.wait([
        for (final check in _active.toList()) check.done.future,
      ]);
      _checks.clear();
      _dirty.clear();
      _debounced.clear();
      unawaited(_changes.close());
    }();
  }
}
