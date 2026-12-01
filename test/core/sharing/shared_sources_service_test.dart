import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/sharing/shared_source_inspector.dart';
import 'package:netpouch/core/sharing/shared_sources_service.dart';
import 'package:netpouch/core/sharing/source_file_inspector.dart';

import 'source_file_inspector_test.dart'
    show MemorySourceAccess, stamp, abcHash, emptyHash;
import '../../storage/shared_files_persistence_test.dart' show RetryStore;

const entry = SharedFile(
  name: '原文件.txt',
  path: 'C:/原文件.txt',
  referenceKey: '原文件',
  sizeBytes: 3,
);

class InspectionStub extends SourceFileInspector {
  InspectionStub() : super(access: MemorySourceAccess([]));
  int calls = 0;
  String digest = abcHash;
  Future<void> Function(SharedFile)? onInspect;
  @override
  Future<SourceFileSnapshot> inspect(
    SharedFile file, {
    SourceInspectionCancellation? cancellation,
  }) async {
    calls++;
    await onInspect?.call(file);
    return SourceFileSnapshot(
      source: file,
      stamp: stamp(3),
      checkedAt: DateTime.utc(2026),
      contentVersion: FileContentVersion(sizeBytes: 3, sha256Hex: digest),
    );
  }
}

SharedSourcesService service(
  SharedFilesRepository repository,
  SourceFileInspector inspector,
) => SharedSourcesService(
  repository: repository,
  inspector: SharedSourceInspector(
    repository: repository,
    inspector: inspector,
  ),
);

void main() {
  test('新登记先检查，摘要保存后才公开可用，重复刷新合并并保留首次版本', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([entry]);
    final id = repository.files.single.shareId!;
    final version = repository.files.single.version;
    final gate = Completer<void>();
    final stub = InspectionStub()..onInspect = (_) => gate.future;
    final sources = service(repository, stub)..start();
    expect(sources.catalogFiles.single.available, false);
    final first = sources.refresh();
    final second = sources.refresh();
    expect(stub.calls, 1);
    gate.complete();
    await Future.wait([first, second]);
    expect(sources.snapshot[id], SharedSourceStatus.ready);
    expect(sources.catalogFiles.single.available, true);
    expect(sources.catalogFiles.single.contentSha256, abcHash);
    expect(repository.files.single.version, version);
    await sources.close();
    await repository.close();
  });

  test('相同内容复查不换版本，内容改变后保留共享 ID 并更换登记版本', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([entry]);
    final id = repository.files.single.shareId;
    final stub = InspectionStub();
    final sources = service(repository, stub);
    await sources.refresh();
    final version = repository.files.single.version;
    await sources.refresh();
    expect(repository.files.single.version, version);
    stub.digest = emptyHash;
    await sources.refresh();
    expect(repository.files.single.shareId, id);
    expect(repository.files.single.version, isNot(version));
    expect(repository.files.single.contentSha256, emptyHash);
    await sources.close();
    await repository.close();
  });

  test('保存失败不公开新摘要或新版本，重试后才提交', () async {
    final store = RetryStore();
    final repository = SharedFilesRepository(store: store);
    await repository.addAll([entry]);
    final version = repository.files.single.version;
    store.fail = true;
    final sources = service(repository, InspectionStub());
    await sources.refresh();
    expect(sources.snapshot.values.single, SharedSourceStatus.saveFailed);
    expect(sources.catalogFiles.single.available, false);
    expect(repository.files.single.contentSha256, isNull);
    expect(repository.files.single.version, version);
    store.fail = false;
    await sources.refresh();
    expect(sources.catalogFiles.single.available, true);
    await sources.close();
    await repository.close();
  });

  test('检查失败保留清单身份并标为不可用，恢复后可重新检查', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([entry]);
    final stub = InspectionStub()
      ..onInspect = (_) async {
        throw const SourceFileInspectionException(SourceFileIssue.unavailable);
      };
    final sources = service(repository, stub);
    await sources.refresh();
    expect(sources.catalogFiles.single.available, false);
    expect(repository.files, hasLength(1));
    stub.onInspect = null;
    await sources.refresh();
    expect(sources.catalogFiles.single.available, true);
    await sources.close();
    await repository.close();
  });

  test('最多并行两个文件，撤销排队登记不再检查，迟到结果不会恢复清单', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([
      entry,
      const SharedFile(
        name: '第二个',
        path: 'C:/第二个',
        referenceKey: '第二个',
        sizeBytes: 3,
      ),
      const SharedFile(
        name: '第三个',
        path: 'C:/第三个',
        referenceKey: '第三个',
        sizeBytes: 3,
      ),
    ]);
    final files = repository.files;
    final gates = <String, Completer<void>>{};
    final stub = InspectionStub()
      ..onInspect = (file) => (gates[file.shareId!] = Completer<void>()).future;
    final sources = service(repository, stub);
    final checking = sources.refresh();
    expect(gates, hasLength(2));
    await repository.remove(files[2]);
    await repository.remove(files[0]);
    await Future<void>.delayed(Duration.zero);
    for (final gate in gates.values) {
      gate.complete();
    }
    await checking;
    expect(stub.calls, 2);
    expect(sources.catalogFiles.single.shareId, files[1].shareId);
    expect(sources.catalogFiles.single.available, true);
    await sources.close();
    await repository.close();
  });

  test('关闭时取消检查并等待已开始任务，退出后不再改写仓库', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([entry]);
    final gate = Completer<void>();
    final sources = service(
      repository,
      InspectionStub()..onInspect = (_) => gate.future,
    );
    final checking = sources.refresh();
    var closed = false;
    final closing = sources.close().then((_) {
      closed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(closed, false);
    gate.complete();
    await Future.wait([checking, closing]);
    expect(repository.files.single.contentSha256, isNull);
    expect(sources.catalogFiles.single.available, false);
    await repository.close();
  });
}
