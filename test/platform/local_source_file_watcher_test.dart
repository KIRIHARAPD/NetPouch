import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/platform/local_source_file_watcher.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-source-watch-');
  });
  tearDown(() => directory.delete(recursive: true));

  test('真实父目录监听只报告已登记的目标，不把同目录其他文件归到目标', () async {
    final a = await File('${directory.path}/一.txt').writeAsString('abc');
    final b = await File('${directory.path}/二.txt').writeAsString('xyz');
    final watcher = LocalSourceFileWatcher(
      pollInterval: const Duration(days: 1),
    );
    final events = <Set<String>>[];
    final subscription = watcher.changes.listen(events.add);
    watcher.update({'一': a.path, '二': b.path});
    try {
      await watcher.scan();
      final changed = watcher.changes
          .firstWhere((ids) => ids.contains('一'))
          .timeout(const Duration(seconds: 5));
      await a.writeAsString('abcd');
      expect(await changed, {'一'});
      expect(events.expand((ids) => ids), isNot(contains('二')));
    } finally {
      await subscription.cancel();
      await watcher.close();
    }
  });

  test('无原生监听句柄时元数据扫描检测删除与同路径恢复，未变化不重复报告', () async {
    final file = await File('${directory.path}/文件.txt').writeAsString('abc');
    final watcher = LocalSourceFileWatcher(
      maxDirectories: 0,
      pollInterval: const Duration(days: 1),
    );
    final events = <Set<String>>[];
    final subscription = watcher.changes.listen(events.add);
    watcher.update({'文件': file.path});
    try {
      await watcher.scan();
      expect(events, isEmpty);
      await file.delete();
      await watcher.scan();
      expect(events, [
        {'文件'},
      ]);
      await watcher.scan();
      expect(events, hasLength(1));
      await file.writeAsString('恢复内容');
      await watcher.scan();
      expect(events, [
        {'文件'},
        {'文件'},
      ]);
    } finally {
      await subscription.cancel();
      await watcher.close();
    }
  });

  test('父目录原本不存在时仍能轮询发现新文件', () async {
    final child = Directory('${directory.path}/后来出现');
    final file = File('${child.path}/文件.txt');
    final watcher = LocalSourceFileWatcher(
      maxDirectories: 0,
      pollInterval: const Duration(days: 1),
    );
    final events = <Set<String>>[];
    final subscription = watcher.changes.listen(events.add);
    watcher.update({'文件': file.path});
    try {
      await watcher.scan();
      await child.create();
      await file.writeAsString('abc');
      await watcher.scan();
      expect(events, [
        {'文件'},
      ]);
    } finally {
      await subscription.cancel();
      await watcher.close();
    }
  });

  test('替换文件路径后重建元数据基线，撤销后不再报告旧引用', () async {
    final a = await File('${directory.path}/旧.txt').writeAsString('旧');
    final b = await File('${directory.path}/新.txt').writeAsString('新内容');
    final watcher = LocalSourceFileWatcher(
      maxDirectories: 0,
      pollInterval: const Duration(days: 1),
    );
    final events = <Set<String>>[];
    final subscription = watcher.changes.listen(events.add);
    try {
      watcher.update({'文件': a.path});
      await watcher.scan();
      watcher.update({'文件': b.path});
      await watcher.scan();
      expect(events, isEmpty);
      watcher.update({});
      await b.writeAsString('不再共享');
      await watcher.scan();
      expect(events, isEmpty);
      await watcher.close();
      watcher.update({'文件': a.path});
      await a.writeAsString('关闭后变更');
      await watcher.scan();
      expect(events, isEmpty);
    } finally {
      await subscription.cancel();
      await watcher.close();
    }
  });

  test('目录监听配额不足的文件仍通过元数据轮询检测，不丢共享 ID', () async {
    final first = await Directory('${directory.path}/一').create();
    final second = await Directory('${directory.path}/二').create();
    final a = await File('${first.path}/一.txt').writeAsString('abc');
    final b = await File('${second.path}/二.txt').writeAsString('xyz');
    final watcher = LocalSourceFileWatcher(
      maxDirectories: 1,
      pollInterval: const Duration(days: 1),
    );
    final events = <Set<String>>[];
    final subscription = watcher.changes.listen(events.add);
    watcher.update({'一': a.path, '二': b.path});
    try {
      await watcher.scan();
      await b.writeAsString('xyzz');
      await watcher.scan();
      expect(events, contains(equals({'二'})));
    } finally {
      await subscription.cancel();
      await watcher.close();
    }
  });
}
