import '../models/shared_file.dart';
import '../models/terminal_identity.dart';
import 'terminal_metadata.dart';

/// 对外共享文件的最小资料，类型本身没有本机路径和授权引用字段。
class SharedFileMetadata {
  SharedFileMetadata({
    required this.shareId,
    required this.name,
    required this.sizeBytes,
    required this.version,
    this.available = true,
    this.contentSha256,
  }) {
    if (!TerminalIdentity.isValidId(shareId) ||
        !TerminalIdentity.isValidId(version) ||
        name.isEmpty ||
        name.runes.length > 1024 ||
        RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(name) ||
        sizeBytes < 0 ||
        (contentSha256 != null &&
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(contentSha256!))) {
      throw const FormatException('共享文件资料无效');
    }
  }

  factory SharedFileMetadata.fromLocal(
    SharedFile file, {
    bool available = true,
  }) {
    if (file.shareId == null || file.version == null) {
      throw const FormatException('共享文件尚未保存网络身份');
    }
    return SharedFileMetadata(
      shareId: file.shareId!,
      name: file.name,
      sizeBytes: file.sizeBytes,
      version: file.version!,
      available: available,
      contentSha256: available ? file.contentSha256 : null,
    );
  }

  factory SharedFileMetadata.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['shareId'] is! String ||
        value['name'] is! String ||
        value['sizeBytes'] is! int ||
        value['version'] is! String ||
        (value.containsKey('available') && value['available'] is! bool) ||
        (value.containsKey('contentSha256') &&
            value['contentSha256'] is! String)) {
      throw const FormatException('共享文件资料缺少必要字段');
    }
    return SharedFileMetadata(
      shareId: value['shareId'] as String,
      name: value['name'] as String,
      sizeBytes: value['sizeBytes'] as int,
      version: value['version'] as String,
      available: value['available'] as bool? ?? true,
      contentSha256: value['contentSha256'] as String?,
    );
  }

  final String shareId;
  final String name;
  final int sizeBytes;

  /// 不透明登记标记，检查到内容变化后更新，不能代替下载完成后的内容校验。
  final String version;

  /// 兼容旧清单缺少此字段；下载阶段仍须重新核对实际来源和内容。
  final bool available;
  final String? contentSha256;

  Map<String, Object> toJson() => {
    'shareId': shareId,
    'name': name,
    'sizeBytes': sizeBytes,
    'version': version,
    if (!available) 'available': false,
    'contentSha256': ?contentSha256,
  };
}

/// 每次请求读取已提交的共享快照，并附终端 ID，避免动态地址复用时串用清单。
class SharedCatalog {
  SharedCatalog({
    required this.terminalId,
    required Iterable<SharedFileMetadata> files,
    this.protocolVersion = TerminalMetadata.currentProtocolVersion,
  }) : files = List.unmodifiable(files) {
    if (!TerminalIdentity.isValidId(terminalId) ||
        protocolVersion < 1 ||
        this.files.length > maxFiles ||
        this.files.map((file) => file.shareId).toSet().length !=
            this.files.length) {
      throw const FormatException('共享清单身份、版本或记录数量无效');
    }
  }

  static const maxFiles = 10000;
  final String terminalId;
  final int protocolVersion;
  final List<SharedFileMetadata> files;

  factory SharedCatalog.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['terminalId'] is! String ||
        value['protocolVersion'] is! int ||
        value['files'] is! List ||
        (value['files'] as List).length > maxFiles) {
      throw const FormatException('共享清单格式无效');
    }
    return SharedCatalog(
      terminalId: value['terminalId'] as String,
      protocolVersion: value['protocolVersion'] as int,
      files: (value['files'] as List).map(SharedFileMetadata.fromJson),
    );
  }

  Map<String, Object> toJson() => {
    'terminalId': terminalId,
    'protocolVersion': protocolVersion,
    'files': files.map((file) => file.toJson()).toList(),
  };
}
