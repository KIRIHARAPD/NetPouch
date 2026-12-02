import 'dart:io';

import 'source_file_snapshot.dart';
import 'terminal_identity.dart';

/// 用户确认的是这次实际读取到的内容与元数据。该对象只在本次运行使用，不保存覆盖许可。
class ReplacementApproval {
  ReplacementApproval({
    required this.path,
    required this.content,
    required this.stamp,
  });
  final String path;
  final FileContentVersion content;
  final SourceFileStamp stamp;
}

/// 专用目录中的新版和旧文件备份。started 仅用于识别中断后的磁盘状态，不是覆盖许可。
class FileReplacement {
  FileReplacement({
    required this.id,
    required this.target,
    required this.parent,
    this.started = false,
    this.previousContent,
  }) {
    if (!TerminalIdentity.isValidId(id) ||
        !File(target).isAbsolute ||
        !Directory(parent).isAbsolute ||
        [target, parent].any((p) => p.contains('\u0000') || p.length > 32767) ||
        started != (previousContent != null)) {
      throw const FormatException('文件覆盖记录无效');
    }
  }
  final String id;
  final String target;
  final String parent;
  final bool started;
  final FileContentVersion? previousContent;
  String get directory => '$parent/.netpouch-replace-$id';
  String get incoming => File('$directory/incoming').absolute.path;
  String get backup => File('$directory/previous').absolute.path;
  FileReplacement beginning(ReplacementApproval approval) => FileReplacement(
    id: id,
    target: target,
    parent: parent,
    started: true,
    previousContent: approval.content,
  );
  Map<String, Object> toJson() => {
    'id': id,
    'target': target,
    'parent': parent,
    'started': started,
    if (previousContent case final content?)
      'previousContent': {
        'sizeBytes': content.sizeBytes,
        'sha256Hex': content.sha256Hex,
      },
  };
  factory FileReplacement.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['id'] is! String ||
        value['target'] is! String ||
        value['parent'] is! String ||
        value['started'] is! bool) {
      throw const FormatException('文件覆盖记录格式无效');
    }
    FileContentVersion? content;
    if (value.containsKey('previousContent')) {
      final raw = value['previousContent'];
      if (raw is! Map<String, dynamic> ||
          raw['sizeBytes'] is! int ||
          raw['sha256Hex'] is! String) {
        throw const FormatException('覆盖前文件摘要无效');
      }
      content = FileContentVersion(
        sizeBytes: raw['sizeBytes'] as int,
        sha256Hex: raw['sha256Hex'] as String,
      );
    }
    return FileReplacement(
      id: value['id'] as String,
      target: value['target'] as String,
      parent: value['parent'] as String,
      started: value['started'] as bool,
      previousContent: content,
    );
  }
}
