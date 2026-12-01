import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/models/shared_file.dart';
import '../core/models/terminal_identity.dart';
import '../core/ports/shared_files_store.dart';

/// 应用数据目录下的共享引用清单；带版本号，并在格式异常时拒绝覆盖。
class SharedFilesJsonStore implements SharedFilesStore {
  SharedFilesJsonStore(this.file);

  final File file;

  /// 存储位置由操作系统提供，不依赖应用的启动工作目录。
  static Future<SharedFilesJsonStore> open() async {
    final directory = await getApplicationSupportDirectory();
    return SharedFilesJsonStore(File('${directory.path}/shared_files.json'));
  }

  @override
  Future<List<SharedFile>> load() async {
    final String contents;
    try {
      contents = await file.readAsString();
    } on PathNotFoundException {
      return [];
    }
    final document = jsonDecode(contents);
    if (document is! Map<String, dynamic> ||
        document['version'] is! int ||
        ![1, 2, 3].contains(document['version']) ||
        document['files'] is! List) {
      throw const FormatException('共享清单格式或版本不受支持');
    }
    final result = <SharedFile>[];
    for (final item in document['files'] as List) {
      if (item is! Map<String, dynamic> ||
          item['name'] is! String ||
          (item['name'] as String).isEmpty ||
          item['path'] is! String ||
          (item['path'] as String).isEmpty ||
          item['referenceKey'] is! String ||
          (item['referenceKey'] as String).isEmpty ||
          item['sizeBytes'] is! int ||
          (item['sizeBytes'] as int) < 0) {
        throw const FormatException('共享文件记录无效');
      }
      final current = document['version'] != 1;
      final digest = document['version'] == 3 ? item['contentSha256'] : null;
      if (digest != null &&
          (digest is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest))) {
        throw const FormatException('共享文件内容摘要无效');
      }
      if (current &&
          (item['shareId'] is! String ||
              item['version'] is! String ||
              !TerminalIdentity.isValidId(item['shareId'] as String) ||
              !TerminalIdentity.isValidId(item['version'] as String))) {
        throw const FormatException('共享 ID 或版本标记无效');
      }
      result.add(
        SharedFile(
          name: item['name'] as String,
          path: item['path'] as String,
          referenceKey: item['referenceKey'] as String,
          sizeBytes: item['sizeBytes'] as int,
          shareId: current ? item['shareId'] as String : null,
          version: current ? item['version'] as String : null,
          contentSha256: digest as String?,
        ),
      );
    }
    return result;
  }

  @override
  Future<void> save(List<SharedFile> files) async {
    final identified = files.map((file) => file.identified()).toList();
    final document = jsonEncode({
      'version': 3,
      'files': [
        for (final file in identified)
          {
            'name': file.name,
            'path': file.path,
            'referenceKey': file.referenceKey,
            'sizeBytes': file.sizeBytes,
            'shareId': file.shareId,
            'version': file.version,
            'contentSha256': file.contentSha256,
          },
      ],
    });
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    // 完整写入并刷新新清单后，才替换旧清单。
    await temporary.writeAsString(document, flush: true);
    await temporary.rename(file.path);
  }
}
