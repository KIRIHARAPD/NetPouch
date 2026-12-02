import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:win32/win32.dart' as win32;
import 'package:netpouch/core/ports/download_disk_space.dart';
import 'package:netpouch/core/ports/download_target.dart';
import 'package:netpouch/core/transfer/download_storage_error.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/platform/windows_download_disk_space.dart';
import 'package:netpouch/platform/windows_download_storage.dart';

/// 使用可控容量验证边界，不耗尽测试机磁盘或改变真实目录权限。
class FakeDiskSpace implements DownloadDiskSpace {
  FakeDiskSpace(this.bytes);
  int bytes;
  final directories = <String>[];
  @override
  Future<int> availableBytes(String directory) async {
    directories.add(directory);
    return bytes;
  }
}

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-storage-');
  });
  tearDown(() => directory.delete(recursive: true));

  test('Windows 系统码按类型分类，提示包含中文阶段且不暴露底层外语或路径', () {
    final cases = {
      112: DownloadStorageIssue.diskFull,
      39: DownloadStorageIssue.diskFull,
      5: DownloadStorageIssue.permissionDenied,
      1314: DownloadStorageIssue.permissionDenied,
      32: DownloadStorageIssue.fileBusy,
      33: DownloadStorageIssue.fileBusy,
      80: DownloadStorageIssue.targetExists,
      183: DownloadStorageIssue.targetExists,
      19: DownloadStorageIssue.readOnly,
      2: DownloadStorageIssue.pathUnavailable,
      3: DownloadStorageIssue.pathUnavailable,
      21: DownloadStorageIssue.pathUnavailable,
      53: DownloadStorageIssue.pathUnavailable,
      206: DownloadStorageIssue.pathUnavailable,
      9999: DownloadStorageIssue.unknown,
    };
    for (final entry in cases.entries) {
      final error = windowsDownloadError(entry.key, DownloadStorageStage.write);
      expect(error.issue, entry.value);
      expect(error.stage, DownloadStorageStage.write);
      expect(error.osErrorCode, entry.key);
      expect(error.message, startsWith('写入临时文件失败'));
      expect(error.toString(), isNot(contains('C:/')));
    }
  });

  test('真实 Windows 查询返回当前用户可用字节，路径失效返回容量阶段错误', () async {
    final query = WindowsDownloadDiskSpace();
    expect(await query.availableBytes(directory.path), greaterThanOrEqualTo(0));
    await expectLater(
      query.availableBytes('${directory.path}/不存在'),
      throwsA(
        isA<DownloadStorageException>().having(
          (e) => e.stage,
          '错误阶段',
          DownloadStorageStage.capacity,
        ),
      ),
    );
  });

  for (final required in [0, 100]) {
    test('新增 $required 字节需要同时保留元数据空间，恰好满足边界可继续', () async {
      final space = FakeDiskSpace(required + 15);
      final factory = LocalDownloadTargetFactory(
        diskSpace: space,
        reserveBytes: 16,
      );
      final path = '${directory.path}/目标.txt';
      await expectLater(
        factory.ensureCapacity(path, required),
        throwsA(
          isA<DownloadStorageException>().having(
            (e) => e.issue,
            '空间不足原因',
            DownloadStorageIssue.diskFull,
          ),
        ),
      );
      expect(directory.listSync(), isEmpty);
      space.bytes++;
      await factory.ensureCapacity(path, required);
      expect(space.directories.last, await directory.resolveSymbolicLinks());
    });
  }

  test('保存父目录不存在时不查询虚构容量，返回路径提示', () async {
    final space = FakeDiskSpace(10000);
    await expectLater(
      LocalDownloadTargetFactory(diskSpace: space)
          .ensureCapacity('${directory.path}/不存在/目标.txt', 1),
      throwsA(
        isA<DownloadStorageException>().having(
          (e) => e.issue,
          '错误原因',
          DownloadStorageIssue.pathUnavailable,
        ),
      ),
    );
    expect(space.directories, isEmpty);
  });

  test('真实 Windows 文件占用阻止提交，释放句柄后可重试且内容不丢失', () async {
    final path = '${directory.path}/目标.txt';
    final target = await LocalDownloadTargetFactory().create(
      path,
    ) as PersistentDownloadTarget;
    await target.write([97, 98, 99]);
    await target.suspend();
    final part =
        '${target.parentPath}/.netpouch-${target.temporaryId}/content.part';
    final opened = using(
      (arena) => win32.CreateFile(
        win32.PCWSTR(part.toNativeUtf16(allocator: arena)),
        win32.GENERIC_READ,
        win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE,
        null,
        win32.OPEN_EXISTING,
        win32.FILE_ATTRIBUTE_NORMAL,
        null,
      ),
    );
    expect(opened.value, isNot(win32.INVALID_HANDLE_VALUE));
    try {
      await expectLater(
        target.commit(checkCancelled: () {}),
        throwsA(
          isA<DownloadStorageException>()
              .having((e) => e.issue, '被占用原因', DownloadStorageIssue.fileBusy)
              .having((e) => e.stage, '错误阶段', DownloadStorageStage.commit),
        ),
      );
      expect(await File(part).exists(), true);
    } finally {
      win32.CloseHandle(opened.value);
    }
    await target.commit(checkCancelled: () {});
    expect(await File(path).readAsString(), 'abc');
  });
}
