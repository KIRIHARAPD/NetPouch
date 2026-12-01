import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/ports/shared_files_store.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/features/workspace/workspace_view_model.dart';
import 'package:netpouch/platform/file_selection_service.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';

const first = SharedFile(
  name: '文件.txt',
  path: '/first.txt',
  referenceKey: 'first',
  sizeBytes: 8,
  shareId: '919108f7-52d1-4320-9bac-f847db4148a8',
  version: '919108f7-52d1-4320-9bac-f847db4148a9',
);
const second = SharedFile(
  name: '照片.jpg',
  path: '/second.jpg',
  referenceKey: 'second',
  sizeBytes: 2048,
  shareId: '919108f7-52d1-4320-9bac-f847db4148aa',
  version: '919108f7-52d1-4320-9bac-f847db4148ab',
);

class RetryStore implements SharedFilesStore {
  bool fail = false;
  List<SharedFile> saved = [];

  @override
  Future<List<SharedFile>> load() async => [...saved];

  @override
  Future<void> save(List<SharedFile> files) async {
    if (fail) throw const FileSystemException('没有写入权限');
    saved = [...files];
  }
}

void main() {
  late Directory directory;
  late File document;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-persistence-');
    document = File('${directory.path}/shared_files.json');
  });
  tearDown(() async => directory.delete(recursive: true));

  test('首次启动时，保存变更前不创建清单文件', () async {
    final repository = SharedFilesRepository(
      store: SharedFilesJsonStore(document),
    );
    await repository.restore();
    expect(repository.files, isEmpty);
    expect(await document.exists(), false);
  });

  test('重启后恢复文件元数据，已停止共享的记录不再出现', () async {
    final repository = SharedFilesRepository(
      store: SharedFilesJsonStore(document),
    );
    await repository.restore();
    await repository.addAll([first, second]);
    final restarted = SharedFilesRepository(
      store: SharedFilesJsonStore(document),
    );
    await restarted.restore();
    expect(restarted.files.map((file) => file.name), ['文件.txt', '照片.jpg']);
    expect(restarted.files.first.path, first.path);
    expect(restarted.files.last.sizeBytes, second.sizeBytes);
    await restarted.remove(first);
    final restartedAgain = SharedFilesRepository(
      store: SharedFilesJsonStore(document),
    );
    await restartedAgain.restore();
    expect(restartedAgain.files.map((file) => file.referenceKey), ['second']);
  });

  test('并发变更按顺序保存，不丢失更新', () async {
    final repository = SharedFilesRepository(
      store: SharedFilesJsonStore(document),
    );
    await Future.wait([
      repository.addAll([first]),
      repository.addAll([first, second]),
      repository.remove(first),
    ]);
    final restored = await SharedFilesJsonStore(document).load();
    expect(restored.map((file) => file.referenceKey), ['second']);
    expect(repository.files.map((file) => file.referenceKey), ['second']);
  });

  test('不静默覆盖损坏或格式未知的数据', () async {
    for (final content in [
      'broken json',
      '{"version":4,"files":[]}',
      '{"version":1,"files":[{"name":12}]}',
    ]) {
      await document.writeAsString(content);
      final repository = SharedFilesRepository(
        store: SharedFilesJsonStore(document),
      );
      await expectLater(repository.restore(), throwsFormatException);
      expect(await document.readAsString(), content);
    }
  });

  test('临时文件写入失败时，保留完整的旧清单', () async {
    final store = SharedFilesJsonStore(document);
    await store.save([first]);
    final previous = await document.readAsString();
    await Directory('${document.path}.tmp').create();
    await expectLater(
      store.save([second]),
      throwsA(isA<FileSystemException>()),
    );
    expect(await document.readAsString(), previous);
  });

  test('写入失败时保留内存状态，并允许后续重试', () async {
    final store = RetryStore();
    final repository = SharedFilesRepository(store: store);
    await repository.addAll([first]);
    store.fail = true;
    await expectLater(
      repository.addAll([second]),
      throwsA(isA<FileSystemException>()),
    );
    expect(repository.files, [first]);
    expect(store.saved, [first]);
    store.fail = false;
    await repository.addAll([second]);
    expect(repository.files, [first, second]);
    expect(store.saved, [first, second]);
  });

  test('停止共享失败时报告错误，并保留共享记录', () async {
    final store = RetryStore();
    final repository = SharedFilesRepository(store: store);
    await repository.addAll([first]);
    store.fail = true;
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: FileSelectionService(),
    );
    addTearDown(vm.dispose);
    await vm.stopSharing(first);
    expect(vm.sharedFiles, [first]);
    expect(vm.errorMessage, isNotNull);
    expect(vm.isSelecting, false);
  });
}
