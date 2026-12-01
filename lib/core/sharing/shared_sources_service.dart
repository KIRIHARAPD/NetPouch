import 'dart:async';

import '../models/shared_file.dart';
import '../models/source_file_snapshot.dart';
import '../protocol/shared_catalog.dart';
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
}

/// 应用级源文件检查调度；最多并行两个文件，同一登记合并进行中的检查。
/// 状态不落盘，启动必须重新检查；摘要保存成功后才标为可用。
class SharedSourcesService {
  SharedSourcesService({required this.repository, required this.inspector});
  final SharedFilesRepository repository;
  final SharedSourceInspector inspector;
  final _checks = <String, _Check>{};
  final _queue = <_Check>[];
  final _active = <_Check>{};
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
    _repositoryChanges = repository.changes.listen((_) => _sync());
    _sync();
  }

  void _sync() {
    if (_closed) return;
    for (final id in _checks.keys.toList()) {
      if (!identical(_checks[id]!.token, repository.registrationToken(id))) {
        _checks.remove(id)!.cancellation.cancel();
      }
    }
    for (final file in repository.files) {
      final id = file.shareId!;
      if (!_checks.containsKey(id)) _schedule(id);
    }
    _discardStale();
    _emit();
    _drain();
  }

  Future<void> refresh() {
    if (_closed) return Future.error(StateError('源文件检查服务已关闭'));
    start();
    final pending = <Future<void>>[];
    for (final file in repository.files) {
      final old = _checks[file.shareId];
      final check = old != null && old.status == SharedSourceStatus.checking
          ? old
          : _schedule(file.shareId!);
      pending.add(check.done.future);
    }
    _emit();
    _drain();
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
      final check = _queue.removeAt(0);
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
      await repository.applyInspection(result, check.token);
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
      if (!_closed) _emit();
      check.done.complete();
      _drain();
    }
  }

  void _emit() => _changes.add(snapshot);

  Future<void> close() {
    _closed = true;
    return _closing ??= () async {
      await _repositoryChanges?.cancel();
      for (final check in _checks.values) {
        check.cancellation.cancel();
      }
      _discardStale();
      // 等已开始的检查及持久化结束后，应用才能释放身份目录锁。
      await Future.wait([
        for (final check in _active.toList()) check.done.future,
      ]);
      _checks.clear();
      unawaited(_changes.close());
    }();
  }
}
