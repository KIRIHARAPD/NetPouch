import 'dart:async';

import 'package:netpouch/core/ports/source_file_watcher.dart';

/// 精确控制变化时机，避免用磁盘或系统事件延迟猜测检查与持久化竞态。
class ManualSourceFileWatcher implements SourceFileWatcher {
  final events = StreamController<Set<String>>.broadcast(sync: true);
  Map<String, String> paths = {};
  bool closed = false;
  @override
  Stream<Set<String>> get changes => events.stream;
  @override
  void update(Map<String, String> value) {
    paths = Map.of(value);
  }

  void change(String id) => events.add({id});
  @override
  Future<void> close() async {
    closed = true;
    unawaited(events.close());
  }
}
