import 'peer_address.dart';
import 'terminal_identity.dart';

enum PeerPlatform { windows, android, ios, ipados, macos, linux, unknown }

/// 另一个 NetPouch 实例最近一次已知的状态。
class Peer {
  Peer({
    required this.terminalId,
    required String name,
    required this.platform,
    required this.protocolVersion,
    required Iterable<PeerAddress> addresses,
    required this.isOnline,
    required DateTime lastSeenAt,
  }) : name = name.trim(),
       addresses = List.unmodifiable(addresses.toSet()),
       lastSeenAt = lastSeenAt.toUtc() {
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
    if (isOnline && this.addresses.isEmpty) {
      throw ArgumentError('在线终端必须具有连接地址');
    }
  }

  final String terminalId;
  final String name;
  final PeerPlatform platform;
  final int protocolVersion;
  final List<PeerAddress> addresses;
  final bool isOnline;

  // 本机最近一次观察到对方的时间，不使用远端设备的时钟。
  final DateTime lastSeenAt;

  bool hasSameIdentity(Peer other) => terminalId == other.terminalId;

  /// 更新名称或地址时，保留原终端身份。
  Peer copyWith({
    String? name,
    PeerPlatform? platform,
    int? protocolVersion,
    Iterable<PeerAddress>? addresses,
    bool? isOnline,
    DateTime? lastSeenAt,
  }) => Peer(
    terminalId: terminalId,
    name: name ?? this.name,
    platform: platform ?? this.platform,
    protocolVersion: protocolVersion ?? this.protocolVersion,
    addresses: addresses ?? this.addresses,
    isOnline: isOnline ?? this.isOnline,
    lastSeenAt: lastSeenAt ?? this.lastSeenAt,
  );
}
