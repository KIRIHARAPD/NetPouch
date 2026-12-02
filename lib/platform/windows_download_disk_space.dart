import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

import '../core/ports/download_disk_space.dart';
import '../core/transfer/download_storage_error.dart';
import 'windows_download_storage.dart';

/// 原生查询在独立隔离区执行，网络目录或可移动盘响应慢时不阻塞界面线程。
class WindowsDownloadDiskSpace implements DownloadDiskSpace {
  @override
  Future<int> availableBytes(String directory) => Isolate.run(() {
    if (!Platform.isWindows) {
      throw DownloadStorageException(
        DownloadStorageIssue.unknown,
        DownloadStorageStage.capacity,
      );
    }
    return using((arena) {
      final available = arena<Uint64>();
      final result = win32.GetDiskFreeSpaceEx(
        win32.PCWSTR(directory.toNativeUtf16(allocator: arena)),
        available,
        null,
        null,
      );
      if (!result.value) {
        throw windowsDownloadError(
          result.error.code,
          DownloadStorageStage.capacity,
        );
      }
      return available.value;
    });
  });
}
