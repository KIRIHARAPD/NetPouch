import 'dart:io';

typedef NetworkInterfaceQuery = Future<List<NetworkInterface>> Function({
  bool includeLoopback,
  bool includeLinkLocal,
  InternetAddressType type,
});

/// 某次查询得到的网卡快照；候选不代表已选定的家庭局域网。
class LocalNetworkInterface {
  LocalNetworkInterface({
    required this.name,
    required this.index,
    required Iterable<InterfaceAddress> addresses,
  }) : addresses = List.unmodifiable(addresses);

  final String name;
  final int index;

  /// 保留系统地址对象及其前缀信息，供后续监听和网卡范围判断使用。
  /// 链路本地 IPv6 地址仍需结合网卡索引处理作用域，不在此处重建地址。
  final List<InterfaceAddress> addresses;
}

/// 区分系统查询失败与没有可用地址，并保留底层原因。
class LocalNetworkInterfacesException implements Exception {
  const LocalNetworkInterfacesException(this.cause);

  final Object cause;

  @override
  String toString() => '无法读取本机网卡地址，请重试';
}

/// 仅读取本机网络配置，不访问互联网，不启动监听或发布服务。
class LocalNetworkInterfaces {
  LocalNetworkInterfaces({NetworkInterfaceQuery? query})
    : _query = query ?? NetworkInterface.list;

  final NetworkInterfaceQuery _query;

  /// 每次重新查询；顺序沿用系统结果，不隐含网卡选择优先级。
  Future<List<LocalNetworkInterface>> query() async {
    final List<NetworkInterface> interfaces;
    try {
      interfaces = await _query(
        includeLoopback: false,
        includeLinkLocal: true,
        type: InternetAddressType.any,
      );
    } catch (error) {
      throw LocalNetworkInterfacesException(error);
    }

    final result = <LocalNetworkInterface>[];
    for (final interface in interfaces) {
      final addresses = interface.addresses.where(_isCandidate).toList();
      if (addresses.isEmpty) continue;
      result.add(
        LocalNetworkInterface(
          name: interface.name,
          index: interface.index,
          addresses: addresses,
        ),
      );
    }
    return List.unmodifiable(result);
  }

  bool _isCandidate(InterfaceAddress address) {
    if (address.type != InternetAddressType.IPv4 &&
        address.type != InternetAddressType.IPv6) {
      return false;
    }
    if (address.isLoopback || address.isMulticast) return false;
    final bytes = address.rawAddress;
    if (bytes.every((byte) => byte == 0)) return false;
    if (address.type == InternetAddressType.IPv4 &&
        bytes.every((byte) => byte == 255)) {
      return false;
    }
    // 保留链路本地、全局及虚拟网卡地址，留给后续明确的选择策略判断。
    return true;
  }
}
