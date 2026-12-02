import '../models/terminal_identity.dart';
import 'checkpoint_digest.dart';

/// 只保存已刷新的断点，不保存 IP；临时目录由随机 ID 与规范化父目录确定。
class DownloadCheckpoint {
  DownloadCheckpoint({
    required this.terminalId,
    required this.shareId,
    required this.version,
    required this.destination,
    required this.received,
    required this.total,
    required this.sha256Hex,
    required this.prefixSha256,
    required this.temporaryId,
    required this.parentPath,
    this.prefixAlgorithm = 'sha256',
    this.readyToSave = false,
    this.taskId,
    this.staging = false,
  }) {
    if ((taskId != null && !TerminalIdentity.isValidId(taskId!)) ||
        (readyToSave && received != total) ||
        !['sha256', CheckpointDigest.algorithm].contains(prefixAlgorithm) ||
        ![
          terminalId,
          shareId,
          version,
          temporaryId,
        ].every(TerminalIdentity.isValidId) ||
        ![
          sha256Hex,
          prefixSha256,
        ].every((s) => RegExp(r'^[0-9a-f]{64}$').hasMatch(s)) ||
        received < 0 ||
        total < received ||
        total > 9007199254740991 ||
        [
          destination,
          parentPath,
        ].any((s) => s.isEmpty || s.length > 32767 || s.contains('\u0000'))) {
      throw const FormatException('下载检查点字段无效');
    }
  }
  final String terminalId;
  final String shareId;
  final String version;
  final String destination;
  final int received;
  final int total;
  final String sha256Hex;
  final String prefixSha256;
  final String temporaryId;
  final String parentPath;
  final String prefixAlgorithm;
  // 新检查点关联同一逻辑任务；旧格式没有关联号，不从 IP 或历史条目猜测。
  final String? taskId;
  // 覆盖用的内部接收副本不能统计为最终文件保存，重启后继续保留这个区别。
  final bool staging;

  /// 仅在整文件及实际磁盘内容均已校验后置位，不能由“进度为 100%”推断。
  final bool readyToSave;
  (String, String, String) get key => (terminalId, shareId, version);

  factory DownloadCheckpoint.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        ![
          'terminalId',
          'shareId',
          'version',
          'destination',
          'sha256Hex',
          'prefixSha256',
          'temporaryId',
          'parentPath',
        ].every((key) => value[key] is String) ||
        value['received'] is! int ||
        value['total'] is! int ||
        (value.containsKey('taskId') && value['taskId'] is! String) ||
        (value.containsKey('staging') && value['staging'] is! bool) ||
        (value.containsKey('readyToSave') && value['readyToSave'] is! bool) ||
        (value.containsKey('prefixAlgorithm') &&
            value['prefixAlgorithm'] is! String)) {
      throw const FormatException('下载检查点格式无效');
    }
    return DownloadCheckpoint(
      terminalId: value['terminalId'] as String,
      shareId: value['shareId'] as String,
      version: value['version'] as String,
      destination: value['destination'] as String,
      received: value['received'] as int,
      total: value['total'] as int,
      sha256Hex: value['sha256Hex'] as String,
      prefixSha256: value['prefixSha256'] as String,
      temporaryId: value['temporaryId'] as String,
      parentPath: value['parentPath'] as String,
      prefixAlgorithm: value['prefixAlgorithm'] as String? ?? 'sha256',
      readyToSave: value['readyToSave'] as bool? ?? false,
      taskId: value['taskId'] as String?,
      staging: value['staging'] as bool? ?? false,
    );
  }

  Map<String, Object> toJson() => {
    'terminalId': terminalId,
    'shareId': shareId,
    'version': version,
    'destination': destination,
    'received': received,
    'total': total,
    'sha256Hex': sha256Hex,
    'prefixSha256': prefixSha256,
    'temporaryId': temporaryId,
    'parentPath': parentPath,
    'prefixAlgorithm': prefixAlgorithm,
    'readyToSave': readyToSave,
    'taskId': ?taskId,
    'staging': staging,
  };
}
