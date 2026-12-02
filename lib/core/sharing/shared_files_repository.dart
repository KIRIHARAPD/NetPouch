import 'dart:async';

import '../models/shared_file.dart';
import '../models/source_file_snapshot.dart';
import '../ports/shared_files_store.dart';

/// 串行管理本机共享清单，只有持久化成功才替换内存中的已提交状态。
class SharedFilesRepository {
  SharedFilesRepository({this._store});

  final SharedFilesStore? _store;
  final List<SharedFile> _files = [];
  final _registrations = <String, Object>{};
  final _byId = <String, SharedFile>{};
  SharedFile? fileFor(String shareId) => _byId[shareId];
  Future<void> _pending = Future.value();
  final _changes = StreamController<List<SharedFile>>.broadcast();
  bool _closed = false;
  Future<void>? _closing;
  Stream<List<SharedFile>> get changes => _changes.stream;

  /// 在同一保存队列中再次核对登记，防止检查结果覆盖撤销或重新加入的记录。
  Future<void> applyInspection(
    SourceFileSnapshot snapshot,
    Object token, {
    bool Function()? isCurrent,
  }) => _enqueue(() async {
    final id = snapshot.source.shareId;
    final index = _files.indexWhere((file) => file.shareId == id);
    if ((isCurrent != null && !isCurrent()) ||
        id == null ||
        index < 0 ||
        !identical(_registrations[id], token) ||
        !identical(_files[index], snapshot.source)) {
      throw const SourceFileInspectionException(SourceFileIssue.notShared);
    }
    final previous = _files[index];
    if (previous.contentSha256 == snapshot.contentVersion.sha256Hex &&
        previous.sizeBytes == snapshot.contentVersion.sizeBytes) {
      return;
    }
    final next = [..._files];
    next[index] = previous.withContent(snapshot.contentVersion);
    await _commit(next, preservedToken: (id, token), canPublish: isCurrent);
  });

  List<SharedFile> get files => List.unmodifiable(_files);

  /// 本次共享登记的本机令牌，撤销后重新加入也会变化，不作为网络字段。
  Object? registrationToken(String shareId) =>
      _closed ? null : _registrations[shareId];

  /// 读取完整快照后统一替换，读取失败时保留当前清单供重试。
  Future<void> restore() => _enqueue(() async {
    final restored = await _store?.load() ?? <SharedFile>[];
    final next = restored.map((file) => file.identified()).toList();
    _validateIdentities(next);
    // 旧清单补齐共享身份并成功写回后才可对外使用，避免每次重启重新换号。
    if (restored.any((file) => file.shareId == null)) {
      await _store?.save(List.unmodifiable(next));
    }
    _replaceFiles(next);
  });

  /// 按本机规范化引用去重；批量导入只提交一次存储写入。
  Future<void> addAll(Iterable<SharedFile> files) {
    final incoming = files.toList();
    return _enqueue(() async {
      final next = [..._files];
      final keys = next.map((file) => file.referenceKey).toSet();
      for (final file in incoming) {
        if (keys.add(file.referenceKey)) next.add(file.identified());
      }
      if (next.length != _files.length) await _commit(next);
    });
  }

  Future<void> remove(SharedFile file) => _enqueue(() async {
    final next = _files
        .where((item) => item.referenceKey != file.referenceKey)
        .toList();
    if (next.length != _files.length) await _commit(next);
  });

  /// 先保存再更新，防止界面显示成功但重启后恢复为旧清单。
  Future<void> _commit(
    List<SharedFile> next, {
    (String, Object)? preservedToken,
    bool Function()? canPublish,
  }) async {
    _validateIdentities(next);
    await _store?.save(List.unmodifiable(next));
    // 文件事件可能在存储等待期间使检查失效；缓存写入不等于允许发布迟到结果。
    if (canPublish != null && !canPublish()) {
      throw const SourceFileInspectionException(SourceFileIssue.cancelled);
    }
    _replaceFiles(next, preservedToken: preservedToken);
  }

  /// 恢复或提交成功后替换快照；保留未变登记的令牌，撤销后重加必须换令牌。
  void _replaceFiles(
    List<SharedFile> next, {
    (String, Object)? preservedToken,
  }) {
    // 摘要更新仍属于同一登记；保留其令牌以免自己的检查提交触发无限重查。
    final previous = {for (final file in _files) file.shareId: file};
    final tokens = {
      for (final file in next)
        file.shareId!: preservedToken?.$1 == file.shareId
            ? preservedToken!.$2
            : identical(previous[file.shareId], file)
            ? (_registrations[file.shareId] ?? Object())
            : Object(),
    };
    _registrations
      ..clear()
      ..addAll(tokens);
    _byId
      ..clear()
      ..addEntries(next.map((file) => MapEntry(file.shareId!, file)));
    _files
      ..clear()
      ..addAll(next);
    _changes.add(files);
  }

  void _validateIdentities(List<SharedFile> files) {
    final ids = <String>{};
    final references = <String>{};
    for (final file in files) {
      if (!ids.add(file.shareId!) || !references.add(file.referenceKey)) {
        throw const FormatException('共享清单含有重复的共享 ID 或文件引用');
      }
    }
  }

  Future<void> _enqueue(Future<void> Function() action) {
    if (_closed) return Future.error(StateError('共享仓库已关闭'));
    final operation = _pending.then((_) => action());
    // 一次写入失败不能阻止后续重试。
    _pending = operation.catchError((Object error) {});
    return operation;
  }

  /// 阻止新操作并等待已提交写入，退出后不再允许按登记令牌读取来源。
  Future<void> close() {
    _closed = true;
    return _closing ??= () async {
      await _pending;
      unawaited(_changes.close());
    }();
  }
}
