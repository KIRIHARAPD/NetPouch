import '../protocol/shared_catalog.dart';
import 'peer.dart';
import 'terminal_identity.dart';

/// 订阅只保存来源身份和登记时的文件资料，不表示已经下载或拥有本地副本。
/// 不保存来源 IP、远端路径；来源改名或换址后仍按完整 ID 关联。
class FileSubscription {
  FileSubscription({
    required this.sourceTerminalId,
    required this.sourceName,
    required this.sourcePlatform,
    required this.file,
    required DateTime createdAt,
  }) : createdAt = createdAt.toUtc() {
    if (!TerminalIdentity.isValidId(sourceTerminalId) ||
        !TerminalIdentity.isValidName(sourceName) ||
        sourceName != sourceName.trim()) {
      throw const FormatException('订阅来源身份或名称无效');
    }
  }

  final String sourceTerminalId;
  final String sourceName;
  final PeerPlatform sourcePlatform;
  final SharedFileMetadata file;
  final DateTime createdAt;

  /// 使用结构化组合键，文件名和来源显示名都不参与去重。
  (String, String) get key => (sourceTerminalId, file.shareId);

  factory FileSubscription.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['sourceTerminalId'] is! String ||
        value['sourceName'] is! String ||
        value['sourcePlatform'] is! String ||
        value['createdAt'] is! String) {
      throw const FormatException('订阅记录缺少必要字段');
    }
    final date = DateTime.tryParse(value['createdAt'] as String);
    if (date == null ||
        !date.isUtc ||
        date.toIso8601String() != value['createdAt']) {
      throw const FormatException('订阅创建时间无效');
    }
    final platform = PeerPlatform.values.where(
      (p) => p.name == value['sourcePlatform'],
    );
    if (platform.isEmpty) throw const FormatException('订阅来源平台无效');
    return FileSubscription(
      sourceTerminalId: value['sourceTerminalId'] as String,
      sourceName: value['sourceName'] as String,
      sourcePlatform: platform.single,
      file: SharedFileMetadata.fromJson(value['file']),
      createdAt: date,
    );
  }

  Map<String, Object> toJson() => {
    'sourceTerminalId': sourceTerminalId,
    'sourceName': sourceName,
    'sourcePlatform': sourcePlatform.name,
    'file': file.toJson(),
    'createdAt': createdAt.toIso8601String(),
  };
}
