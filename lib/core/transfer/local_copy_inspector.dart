import 'dart:io';

import '../models/local_copy.dart';
import '../models/shared_file.dart';
import '../models/source_file_snapshot.dart';
import '../sharing/source_file_inspector.dart';

/// 复用有界、可取消的整文件摘要检查，不以文件时间或大小代替实际内容。
class LocalCopyInspector {
  LocalCopyInspector(this.inspector);
  final SourceFileInspector inspector;

  /// 类型查询在部分系统错误下也返回不存在，再核对系统错误码，避免把权限故障当作删除。
  Future<bool> _isMissing(String path) async {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return false;
    }
    RandomAccessFile? reader;
    try {
      reader = await File(path).open(mode: FileMode.read);
      return false;
    } on FileSystemException catch (error) {
      final code = error.osError?.errorCode;
      return code == 2 || (Platform.isWindows && code == 3);
    } finally {
      await reader?.close();
    }
  }

  Future<LocalCopyStatus> check(
    LocalCopy copy,
    SourceInspectionCancellation token,
  ) async {
    try {
      if (await _isMissing(copy.path)) {
        return LocalCopyStatus.missing;
      }
      final snapshot = await inspector.inspect(
        SharedFile(
          name: '',
          path: copy.path,
          referenceKey: copy.path,
          sizeBytes: copy.sizeBytes,
        ),
        cancellation: token,
      );
      return snapshot.contentVersion.sizeBytes == copy.sizeBytes &&
              snapshot.contentVersion.sha256Hex == copy.sha256Hex
          ? LocalCopyStatus.unchanged
          : LocalCopyStatus.modified;
    } on SourceFileInspectionException catch (error) {
      if (error.issue == SourceFileIssue.cancelled) rethrow;
      if (error.issue == SourceFileIssue.changedDuringRead) {
        return LocalCopyStatus.changedDuringRead;
      }
      // 读取期间删除也区分为缺失；权限和类型变化保守显示无法检查。
      if (await _isMissing(copy.path)) {
        return LocalCopyStatus.missing;
      }
      return LocalCopyStatus.unavailable;
    } on FileSystemException {
      return LocalCopyStatus.unavailable;
    }
  }
}
