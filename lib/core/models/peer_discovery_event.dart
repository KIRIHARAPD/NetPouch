import 'peer_address.dart';
import 'terminal_identity.dart';

/// 服务发现得到的观察记录，尚未通过终端元数据核对。
sealed class PeerDiscoveryEvent {
  PeerDiscoveryEvent({required this.serviceKey}) {
    if (serviceKey.trim().isEmpty) {
      throw ArgumentError.value(serviceKey, 'serviceKey', '服务记录键不能为空');
    }
  }

  /// 适配器提供的记录键，使用方不解析其内容。
  /// 平台暴露网卡编号时应区分接口；聚合记录须在适配器中说明其粒度。
  /// 此键不是终端 ID，报告移除事件时须保留原值。
  final String serviceKey;
}

/// 已解析的服务记录；同一记录的新事件会替换旧地址快照。
final class PeerDiscovered extends PeerDiscoveryEvent {
  PeerDiscovered({
    required super.serviceKey,
    required this.advertisedTerminalId,
    required Iterable<PeerAddress> addresses,
  }) : addresses = List.unmodifiable(addresses.toSet()) {
    if (!TerminalIdentity.isValidId(advertisedTerminalId)) {
      throw ArgumentError.value(
        advertisedTerminalId,
        'advertisedTerminalId',
        '发现资料中的终端 ID 必须是小写的完整 UUIDv4',
      );
    }
    if (this.addresses.isEmpty) {
      throw ArgumentError('已解析的服务必须具有连接地址');
    }
  }

  /// 尚未核对的发现资料，使用前必须通过 HTTP 元数据核对该 ID。
  final String advertisedTerminalId;
  final List<PeerAddress> addresses;
}

/// 仅表示这一条服务记录消失，对方的其他地址仍可能可用。
final class PeerServiceRemoved extends PeerDiscoveryEvent {
  PeerServiceRemoved({required super.serviceKey});
}

/// 仅此服务记录解析失败，不代表整个浏览器发生故障。
final class PeerServiceResolutionFailed extends PeerDiscoveryEvent {
  PeerServiceResolutionFailed({required super.serviceKey, required this.error});

  final Object error;
}
