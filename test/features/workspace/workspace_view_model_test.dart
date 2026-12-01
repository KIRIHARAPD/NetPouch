import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/features/workspace/workspace_view_model.dart';
import 'package:netpouch/platform/file_selection_service.dart';

const first = SharedFile(
  name: 'a.txt',
  path: '/one/a.txt',
  referenceKey: '/one/a.txt',
  sizeBytes: 10,
  shareId: '919108f7-52d1-4320-9bac-f847db4148a8',
  version: '919108f7-52d1-4320-9bac-f847db4148a9',
);
const second = SharedFile(
  name: 'a.txt',
  path: '/two/a.txt',
  referenceKey: '/two/a.txt',
  sizeBytes: 20,
  shareId: '919108f7-52d1-4320-9bac-f847db4148aa',
  version: '919108f7-52d1-4320-9bac-f847db4148ab',
);

class FakeFileSelectionService extends FileSelectionService {
  FakeFileSelectionService(this.select);
  final Future<List<SharedFile>> Function() select;

  @override
  Future<List<SharedFile>> selectFiles() => select();
}

void main() {
  test('同一文件引用去重，其他目录中的同名文件予以保留', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([first, first, second]);
    await repository.addAll([first]);
    expect(repository.files, [first, second]);
    expect(() => repository.files.clear(), throwsUnsupportedError);
  });

  test('取消选择文件时，当前分区和已有文件保持不变', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([first]);
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: FakeFileSelectionService(() async => []),
    );
    addTearDown(vm.dispose);
    vm.selectSection(FileSection.subscribed);
    await vm.shareFiles();
    expect(vm.section, FileSection.subscribed);
    expect(vm.sharedFiles, [first]);
    expect(vm.isSelecting, false);
    expect(vm.errorMessage, isNull);
  });

  test('添加文件后切换到我共享的，重新创建视图模型后保留清单', () async {
    final repository = SharedFilesRepository();
    final service = FakeFileSelectionService(() async => [first]);
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: service,
    );
    vm.selectSection(FileSection.subscribed);
    await vm.shareFiles();
    expect(vm.section, FileSection.shared);
    vm.dispose();
    final restored = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: service,
    );
    addTearDown(restored.dispose);
    expect(restored.sharedFiles, [first]);
  });

  test('选择文件失败时报告错误，不改变清单', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([first]);
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: FakeFileSelectionService(
        () async => throw const FileSystemException('文件不可用'),
      ),
    );
    addTearDown(vm.dispose);
    await vm.shareFiles();
    expect(vm.sharedFiles, [first]);
    expect(vm.errorMessage, isNotNull);
    expect(vm.isSelecting, false);
  });

  test('忽略重复请求，视图模型销毁后不再修改状态', () async {
    final pending = Completer<List<SharedFile>>();
    var calls = 0;
    final repository = SharedFilesRepository();
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: FakeFileSelectionService(() {
        calls++;
        return pending.future;
      }),
    );
    final selecting = vm.shareFiles();
    await vm.shareFiles();
    expect(calls, 1);
    vm.dispose();
    pending.complete([first]);
    await selecting;
    expect(repository.files, isEmpty);
  });

  test('停止共享后保留原文件', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-sharing-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final original = await File('${directory.path}/original.txt')
        .writeAsString('original');
    final file = SharedFile(
      name: 'original.txt',
      path: original.path,
      referenceKey: original.path,
      sizeBytes: 8,
    );
    final repository = SharedFilesRepository();
    await repository.addAll([file]);
    final vm = WorkspaceViewModel(
      sharedFilesRepository: repository,
      fileSelectionService: FakeFileSelectionService(() async => []),
    );
    addTearDown(vm.dispose);
    await vm.stopSharing(file);
    expect(repository.files, isEmpty);
    expect(await original.readAsString(), 'original');
  });
}
