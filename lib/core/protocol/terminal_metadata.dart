import '../models/peer.dart';
import '../models/terminal_identity.dart';

/// 对外公开的终端资料，不包含本机文件路径。
class TerminalMetadata {
  TerminalMetadata({
    required this.terminalId,
    required String name,
    required this.platform,
    this.protocolVersion = currentProtocolVersion,
  }) : name = name.trim() {
    if (!TerminalIdentity.isValidId(terminalId)) {
      throw ArgumentError.value(
        terminalId,
        'terminalId',
        '终端 ID 必须是小写的完整 UUIDv4',
      );
    }
    if (!TerminalIdentity.isValidName(this.name)) {
      throw ArgumentError.value(name, 'name', '终端名称须为 1–40 个字符，且不能包含控制字符');
    }
    if (protocolVersion < 1) {
      throw ArgumentError.value(
        protocolVersion,
        'protocolVersion',
        '协议版本号必须为正整数',
      );
    }
  }

  factory TerminalMetadata.fromIdentity(
    TerminalIdentity identity, {
    required PeerPlatform platform,
  }) => TerminalMetadata(
    terminalId: identity.terminalId,
    name: identity.name,
    platform: platform,
  );

  /// 读取已解码的 JSON 对象，协议兼容性由客户端核对。
  factory TerminalMetadata.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('终端元数据必须是 JSON 对象');
    }
    final terminalId = json['terminalId'];
    final name = json['name'];
    final platformCode = json['platform'];
    final protocolVersion = json['protocolVersion'];
    if (terminalId is! String ||
        name is! String ||
        platformCode is! String ||
        platformCode.trim().isEmpty ||
        protocolVersion is! int) {
      throw const FormatException('终端元数据缺少必要字段或字段类型无效');
    }

    final platform = PeerPlatform.values.firstWhere(
      (platform) => platform.name == platformCode,
      orElse: () => PeerPlatform.unknown,
    );
    try {
      return TerminalMetadata(
        terminalId: terminalId,
        name: name,
        platform: platform,
        protocolVersion: protocolVersion,
      );
    } on ArgumentError {
      throw const FormatException('终端元数据的字段值无效');
    }
  }

  static const currentProtocolVersion = 1;

  final String terminalId;
  final String name;
  final PeerPlatform platform;
  final int protocolVersion;

  Map<String, Object> toJson() => {
    'terminalId': terminalId,
    'name': name,
    'platform': platform.name,
    'protocolVersion': protocolVersion,
  };
}
