import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/ports/shared_files_store.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/features/workspace/workspace_view_model.dart';
import 'package:netpouch/platform/file_selection_service.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';

class DelayedFiles extends FileSelectionService {
  final result = Completer<List<SharedFile>>();
  int calls = 0;

  @override
  Future<List<SharedFile>> readFiles(Iterable<String> paths) {
    calls++;
    return result.future;
  }
}

class FailingStore implements SharedFilesStore {
  @override
  Future<List<SharedFile>> load() async => [];
  @override
  Future<void> save(List<SharedFile> files) async =>
      throw const FileSystemException('没有写入权限');
}

void main() {
  late Directory directory;
  late File original;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-drop-');
    original = await File('${directory.path}/共享 文件.txt').writeAsString('原文件内容');
  });
  tearDown(() => directory.delete(recursive: true));

  test('拖入多个文件自动切换共享、去重并持久保存，原文件不变', () async {
    final second = await File('${directory.path}/照片.png')
        .writeAsBytes([1, 2, 3]);
    final store = SharedFilesJsonStore(
      File('${directory.path}/shared_files.json'),
    );
    final repository = SharedFilesRepository(store: store);
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: FileSelectionService(),
    );
    addTearDown(vm.dispose);
    vm.selectSection(FileSection.subscribed);
    await vm.shareDroppedFiles([original.path, second.path, original.path]);
    await vm.shareDroppedFiles([original.path]);
    expect(vm.section, FileSection.shared);
    expect(vm.sharedFiles.map((file) => file.name), ['共享 文件.txt', '照片.png']);
    expect(vm.sharedFiles.first.sizeBytes, await original.length());
    expect(vm.errorMessage, isNull);
    final restored = SharedFilesRepository(store: store);
    await restored.restore();
    expect(
      restored.files.map((file) => file.referenceKey),
      vm.sharedFiles.map((file) => file.referenceKey),
    );
    expect(await original.readAsString(), '原文件内容');
    expect(await second.readAsBytes(), [1, 2, 3]);
  });

  test('文件夹或不存在的文件导致整批拒绝，不保存部分清单', () async {
    final repository = SharedFilesRepository();
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: FileSelectionService(),
    );
    addTearDown(vm.dispose);
    for (final invalid in [directory.path, '${directory.path}/不存在.txt', '']) {
      await vm.shareDroppedFiles([original.path, invalid]);
      expect(repository.files, isEmpty);
      expect(vm.errorMessage, '无法添加文件，请确认拖入的是可读取的普通文件');
      expect(vm.isSelecting, false);
    }
  });

  test('空拖放不切换分区，忙碌或销毁后不再添加迟到的文件', () async {
    final repository = SharedFilesRepository();
    final service = DelayedFiles();
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: service,
    );
    vm.selectSection(FileSection.subscribed);
    await vm.shareDroppedFiles([]);
    expect(vm.section, FileSection.subscribed);
    final adding = vm.shareDroppedFiles([original.path]);
    expect(vm.section, FileSection.shared);
    await vm.shareDroppedFiles([original.path]);
    expect(service.calls, 1);
    vm.dispose();
    service.result.complete(
      await FileSelectionService().readFiles([original.path]),
    );
    await adding;
    await vm.shareDroppedFiles([original.path]);
    expect(service.calls, 1);
    expect(repository.files, isEmpty);
  });

  test('拖放文件保存失败时保留原清单并显示中文错误', () async {
    final repository = SharedFilesRepository(store: FailingStore());
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: FileSelectionService(),
    );
    addTearDown(vm.dispose);
    await vm.shareDroppedFiles([original.path]);
    expect(repository.files, isEmpty);
    expect(vm.errorMessage, '无法保存共享清单，请重试');
    expect(vm.isSelecting, false);
  });
}
