import 'dart:io';

import 'package:file_selector/file_selector.dart';

import '../core/models/shared_file.dart';

/// 文件系统与界面的边界，选择器和拖放共用普通文件校验与引用规范化。
class FileSelectionService {
  Future<List<SharedFile>> selectFiles() async {
    final selected = await openFiles();
    return readFiles(selected.map((file) => file.path));
  }

  /// 文件选择与桌面拖放共用同一读取入口，仅读取元数据及原文件引用。
  Future<List<SharedFile>> readFiles(Iterable<String> paths) async {
    final incoming = paths.toList();
    final files = <SharedFile>[];

    // 仅读取文件元数据，不加载或复制文件内容。
    for (final originalPath in incoming) {
      if (originalPath.trim().isEmpty) {
        throw const FileSystemException('文件路径不能为空');
      }
      final original = File(originalPath);
      final path = await original.resolveSymbolicLinks();
      final stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file) {
        throw FileSystemException('所选项目不是普通文件', path);
      }
      files.add(
        SharedFile(
          name: original.uri.pathSegments.last,
          path: path,
          referenceKey: Platform.isWindows ? path.toLowerCase() : path,
          sizeBytes: stat.size,
        ),
      );
    }
    return files;
  }
}
