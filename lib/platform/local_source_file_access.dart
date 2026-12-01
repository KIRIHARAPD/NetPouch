import 'dart:io';

import '../core/models/source_file_snapshot.dart';
import '../core/ports/source_file_access.dart';

/// 桌面普通文件引用的只读实现，不更改文件、权限或共享登记版本。
/// 探测到已登记路径被替换为符号链接、目录或其他实体时拒绝读取。
class LocalSourceFileAccess implements SourceFileAccess {
  @override
  Future<SourceFileStamp> probe(String path) async {
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        throw const SourceFileInspectionException(SourceFileIssue.unavailable);
      }
      if (type != FileSystemEntityType.file) {
        throw const SourceFileInspectionException(
          SourceFileIssue.notRegularFile,
        );
      }
      final stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file) {
        throw const SourceFileInspectionException(
          SourceFileIssue.changedDuringRead,
        );
      }
      return SourceFileStamp(
        sizeBytes: stat.size,
        modifiedAt: stat.modified,
        changedAt: stat.changed,
      );
    } on FileSystemException catch (error) {
      throw SourceFileInspectionException(
        SourceFileIssue.unavailable,
        cause: error,
      );
    }
  }

  @override
  Future<SourceFileReader> open(String path) async {
    // 打开前再检查一次类型，但这仍不是原生文件身份锁，不能消除所有替换竞态。
    await probe(path);
    try {
      return _LocalSourceFileReader(await File(path).open(mode: FileMode.read));
    } on FileSystemException catch (error) {
      throw SourceFileInspectionException(
        SourceFileIssue.unavailable,
        cause: error,
      );
    }
  }
}

class _LocalSourceFileReader implements SourceFileReader {
  _LocalSourceFileReader(this.file);
  final RandomAccessFile file;
  @override
  Future<void> seek(int offset) async {
    await file.setPosition(offset);
  }

  @override
  Future<List<int>> read(int maxBytes) async {
    try {
      return await file.read(maxBytes);
    } on FileSystemException catch (error) {
      throw SourceFileInspectionException(
        SourceFileIssue.unavailable,
        cause: error,
      );
    }
  }

  @override
  Future<void> close() => file.close();
}
