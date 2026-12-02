import 'dart:io';

import 'terminal_identity.dart';
import '../transfer/download_models.dart';

/// 接收时确认过的内容基线；独立于订阅版本、临时断点和之后的检查结果。
class LocalCopy {
  LocalCopy({
    required this.terminalId,
    required this.shareId,
    required this.version,
    required this.path,
    required this.sizeBytes,
    required this.sha256Hex,
  }) {
    if (![terminalId, shareId, version].every(TerminalIdentity.isValidId) ||
        path.isEmpty ||
        path.contains('\u0000') ||
        !File(path).isAbsolute ||
        sizeBytes < 0 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256Hex)) {
      throw const FormatException('本地副本基线无效');
    }
  }
  final String terminalId;
  final String shareId;
  final String version;
  final String path;
  final int sizeBytes;
  final String sha256Hex;
  (String, String, String) get sourceKey => (terminalId, shareId, version);
  (String, String, String, String) get key =>
      (terminalId, shareId, version, path);
  DownloadReceipt get receipt =>
      DownloadReceipt(path: path, sizeBytes: sizeBytes, sha256Hex: sha256Hex);

  Map<String, Object> toJson() => {
    'terminalId': terminalId,
    'shareId': shareId,
    'version': version,
    'path': path,
    'sizeBytes': sizeBytes,
    'sha256Hex': sha256Hex,
  };

  factory LocalCopy.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['terminalId'] is! String ||
        value['shareId'] is! String ||
        value['version'] is! String ||
        value['path'] is! String ||
        value['sizeBytes'] is! int ||
        value['sha256Hex'] is! String) {
      throw const FormatException('本地副本记录格式无效');
    }
    return LocalCopy(
      terminalId: value['terminalId'] as String,
      shareId: value['shareId'] as String,
      version: value['version'] as String,
      path: value['path'] as String,
      sizeBytes: value['sizeBytes'] as int,
      sha256Hex: value['sha256Hex'] as String,
    );
  }
}

/// 结果只描述本次只读检查，不作为稍后覆盖文件的授权或原子快照。
enum LocalCopyStatus {
  unchecked,
  checking,
  unchanged,
  modified,
  missing,
  unavailable,
  changedDuringRead;

  String get label => switch (this) {
    unchecked => '本地未检查',
    checking => '正在检查本地文件',
    unchanged => '本地内容一致',
    modified => '本地已修改',
    missing => '本地文件已删除',
    unavailable => '本地文件无法检查',
    changedDuringRead => '检查期间文件变化，请重试',
  };
}
