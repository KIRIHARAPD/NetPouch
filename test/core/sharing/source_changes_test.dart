import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/sharing/shared_source_inspector.dart';
import 'package:netpouch/core/sharing/shared_sources_service.dart';

import '../../support/source_file_watcher_fake.dart';
import '../../storage/shared_files_persistence_test.dart' show RetryStore;
import 'shared_sources_service_test.dart' show entry, InspectionStub;
import 'source_file_inspector_test.dart' show abcHash, emptyHash;

/// 仅在第二次检查提交时阻塞，模拟文件在存储等待期间再次变化。
class GateStore extends RetryStore {
  Completer<void>? started;
  Completer<void>? release;
  @override
  Future<void> save(List<SharedFile> files) async {
    if (started != null && !started!.isCompleted) {
      started!.complete();
      await release!.future;
    }
    await super.save(files);
  }
}

void main() {
  late SharedFilesRepository repository;
  late InspectionStub inspector;
  late ManualSourceFileWatcher watcher;
  late SharedSourcesService sources;
  late String id;
  setUp(() async {
    repository = SharedFilesRepository();
    await repository.addAll([entry]);
    id = repository.files.single.shareId!;
    inspector = InspectionStub();
    watcher = ManualSourceFileWatcher();
    sources = SharedSourcesService(
      repository: repository,
      inspector: SharedSourceInspector(
        repository: repository,
        inspector: inspector,
      ),
      watcher: watcher,
      debounce: Duration.zero,
    );
    await sources.refresh();
  });
  tearDown(() async {
    await sources.close();
    await repository.close();
  });

  test('变化立即撤销可用状态，连续事件合并一次检查，相同内容保留版本但更换读取代次', () async {
    final oldVersion = repository.files.single.version;
    final token = sources.readToken(id);
    final updated = sources.changes.firstWhere(
      (state) => state[id] == SharedSourceStatus.ready && inspector.calls >= 2,
    );
    for (var i = 0; i < 20; i++) {
      watcher.change(id);
    }
    expect(sources.catalogFiles.single.available, false);
    expect(sources.catalogFiles.single.contentSha256, isNull);
    expect(sources.readToken(id), isNull);
    expect(inspector.calls, 1);
    await updated.timeout(const Duration(seconds: 2));
    expect(inspector.calls, 2);
    expect(repository.files.single.version, oldVersion);
    expect(sources.readToken(id), isNot(same(token)));
    expect(watcher.paths[id], entry.path);
  });

  test('同长度内容变化更新摘要和登记版本，保持共享 ID', () async {
    final old = repository.files.single;
    inspector.digest = emptyHash;
    watcher.change(id);
    await sources.refresh();
    expect(repository.files.single.shareId, old.shareId);
    expect(repository.files.single.version, isNot(old.version));
    expect(repository.files.single.contentSha256, emptyHash);
    expect(sources.catalogFiles.single.available, true);
  });

  test('读取期间再次变化作废旧结果，同一共享不并行读取，刷新等到最新一轮', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    var concurrent = 0;
    var maximum = 0;
    inspector.onInspect = (_) async {
      concurrent++;
      if (concurrent > maximum) maximum = concurrent;
      try {
        if (!started.isCompleted) {
          started.complete();
          await release.future;
        }
      } finally {
        concurrent--;
      }
    };
    watcher.change(id);
    final refreshing = sources.refresh();
    await started.future;
    inspector.digest = emptyHash;
    watcher.change(id);
    final latest = sources.refresh();
    expect(inspector.calls, 2);
    expect(repository.files.single.contentSha256, abcHash);
    release.complete();
    await Future.wait([refreshing, latest]);
    expect(inspector.calls, 3);
    expect(maximum, 1);
    expect(repository.files.single.contentSha256, emptyHash);
    expect(sources.catalogFiles.single.available, true);
  });

  test('保存等待期间发生变化，迟到摘要不发布到仓库或可用清单', () async {
    await sources.close();
    await repository.close();
    final store = GateStore();
    repository = SharedFilesRepository(store: store);
    await repository.addAll([entry]);
    id = repository.files.single.shareId!;
    watcher = ManualSourceFileWatcher();
    sources = SharedSourcesService(
      repository: repository,
      inspector: SharedSourceInspector(
        repository: repository,
        inspector: inspector,
      ),
      watcher: watcher,
      debounce: Duration.zero,
    );
    await sources.refresh();
    final published = <String?>[];
    final subscription = repository.changes.listen(
      (files) => published.add(files.single.contentSha256),
    );
    store.started = Completer<void>();
    store.release = Completer<void>();
    inspector.digest = emptyHash;
    watcher.change(id);
    final refreshing = sources.refresh();
    await store.started!.future;
    watcher.change(id);
    inspector.digest = '1' * 64;
    expect(sources.catalogFiles.single.available, false);
    expect(repository.files.single.contentSha256, abcHash);
    store.release!.complete();
    await refreshing;
    expect(repository.files.single.contentSha256, '1' * 64);
    expect(published, isNot(contains(emptyHash)));
    expect(store.saved.single.contentSha256, '1' * 64);
    await subscription.cancel();
  });

  test('删除后保留登记并标记不可用，恢复同路径文件后自动重查', () async {
    final old = repository.files.single;
    inspector.onInspect = (_) async {
      throw const SourceFileInspectionException(SourceFileIssue.unavailable);
    };
    watcher.change(id);
    await sources.refresh();
    expect(repository.files.single.shareId, old.shareId);
    expect(sources.statusOf(id), SharedSourceStatus.unavailable);
    inspector.onInspect = null;
    inspector.digest = emptyHash;
    watcher.change(id);
    await sources.refresh();
    expect(sources.statusOf(id), SharedSourceStatus.ready);
    expect(repository.files.single.version, isNot(old.version));
  });

  test('停止共享后迟到事件不重新建立检查或可用登记', () async {
    await repository.remove(repository.files.single);
    await Future<void>.delayed(Duration.zero);
    final count = inspector.calls;
    watcher.change(id);
    await sources.refresh();
    expect(inspector.calls, count);
    expect(sources.snapshot, isEmpty);
    expect(watcher.paths, isEmpty);
  });

  test('关闭会撤销监听和合并计时器，不执行排队的变化检查', () async {
    watcher.change(id);
    final count = inspector.calls;
    await sources.close();
    expect(watcher.closed, true);
    expect(inspector.calls, count);
    expect(sources.readToken(id), isNull);
  });
}
