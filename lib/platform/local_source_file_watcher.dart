import 'dart:async';
import 'dart:io';

import '../core/ports/source_file_watcher.dart';

class _TrackedSource {
  _TrackedSource(this.path);
  final String path;
  (FileSystemEntityType, int, int, int)? stamp;
}

class _DirectoryWatch {
  _DirectoryWatch(this.path);
  final String path;
  StreamSubscription<FileSystemEvent>? subscription;
  bool failed = false;
}

/// 监听父目录以捕捉编辑器的临时文件替换与重命名，最多占用 64 个目录监听句柄。
/// 非递归监听只筛选已登记路径；串行元数据轮询兜底删除、目录失效和监听失败。
class LocalSourceFileWatcher implements SourceFileWatcher {
  LocalSourceFileWatcher({
    this.pollInterval = const Duration(seconds: 2),
    this.maxDirectories = 64,
  }) {
    if (pollInterval <= Duration.zero || maxDirectories < 0) {
      throw ArgumentError('监听轮询间隔须为正数，目录上限不能为负数');
    }
  }
  final Duration pollInterval;
  final int maxDirectories;
  final _files = <String, _TrackedSource>{};
  final _watches = <String, _DirectoryWatch>{};
  final _events = StreamController<Set<String>>.broadcast(sync: true);
  final _cancelling = <Future<void>>{};
  Timer? _timer;
  Future<void>? _polling;
  Future<void>? _closing;
  bool _closed = false;
  String _key(String path) {
    final absolute = File(path).absolute.path.replaceAll('\\', '/');
    return Platform.isWindows ? absolute.toLowerCase() : absolute;
  }

  @override
  Stream<Set<String>> get changes => _events.stream;

  @override
  void update(Map<String, String> paths) {
    if (_closed) return;
    _files.removeWhere((id, _) => !paths.containsKey(id));
    for (final entry in paths.entries) {
      if (_files[entry.key]?.path != entry.value) {
        _files[entry.key] = _TrackedSource(entry.value);
      }
    }
    _syncDirectories();
    if (_files.isEmpty) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(pollInterval, (_) => _startPoll());
      _startPoll();
    }
  }

  void _cancel(_DirectoryWatch watch) {
    final future = (watch.subscription?.cancel() ?? Future<void>.value())
        .catchError((Object _) {});
    _cancelling.add(future);
    unawaited(future.whenComplete(() => _cancelling.remove(future)));
  }

  void _syncDirectories() {
    final desired = <String, String>{};
    for (final file in _files.values) {
      final parent = File(file.path).absolute.parent.path;
      if (desired.length < maxDirectories) desired[_key(parent)] = parent;
    }
    for (final key in _watches.keys.toList()) {
      if (!desired.containsKey(key) || _watches[key]!.failed) {
        _cancel(_watches.remove(key)!);
      }
    }
    for (final entry in desired.entries) {
      if (_watches.containsKey(entry.key)) continue;
      if (_watches.length + _cancelling.length >= maxDirectories) break;
      final watch = _DirectoryWatch(entry.value);
      _watches[entry.key] = watch;
      void failed() {
        if (_closed || !identical(_watches[entry.key], watch) || watch.failed) {
          return;
        }
        watch.failed = true;
        _emit({
          for (final file in _files.entries)
            if (_key(File(file.value.path).absolute.parent.path) == entry.key)
              file.key,
        });
      }

      try {
        watch.subscription = Directory(watch.path).watch().listen(
          (event) {
            if (_closed || !identical(_watches[entry.key], watch)) return;
            final affected = {
              _key(event.path),
              if (event is FileSystemMoveEvent && event.destination != null)
                _key(event.destination!),
            };
            _emit({
              for (final file in _files.entries)
                if (affected.contains(_key(file.value.path)) ||
                    affected.contains(
                      _key(File(file.value.path).absolute.parent.path),
                    ))
                  file.key,
            });
          },
          onError: (Object _, StackTrace _) => failed(),
          onDone: failed,
        );
      } catch (_) {
        failed();
      }
    }
  }

  void _emit(Set<String> ids) {
    if (!_closed && ids.isNotEmpty) _events.add(Set.unmodifiable(ids));
  }

  void _startPoll() {
    if (_closed || _polling != null || _files.isEmpty) return;
    _polling = _poll().whenComplete(() => _polling = null);
  }

  /// 主动执行或等待一次元数据扫描，供恢复前台及调用方同步基线；不计算内容摘要。
  Future<void> scan() {
    _startPoll();
    return _polling ?? Future<void>.value();
  }

  Future<void> _poll() async {
    for (final entry in _files.entries.toList()) {
      if (_closed) return;
      final tracked = entry.value;
      (FileSystemEntityType, int, int, int) stamp;
      try {
        final stat = await FileStat.stat(tracked.path);
        stamp = (
          stat.type,
          stat.size,
          stat.modified.microsecondsSinceEpoch,
          stat.changed.microsecondsSinceEpoch,
        );
      } catch (_) {
        stamp = (FileSystemEntityType.notFound, -1, 0, 0);
      }
      if (_closed || !identical(_files[entry.key], tracked)) continue;
      final previous = tracked.stamp;
      tracked.stamp = stamp;
      if (previous != null && previous != stamp) _emit({entry.key});
    }
    if (!_closed) _syncDirectories();
  }

  @override
  Future<void> close() {
    _closed = true;
    _timer?.cancel();
    return _closing ??= () async {
      for (final watch in _watches.values) {
        _cancel(watch);
      }
      _watches.clear();
      await _polling;
      await Future.wait(_cancelling.toList());
      _files.clear();
      unawaited(_events.close());
    }();
  }
}
