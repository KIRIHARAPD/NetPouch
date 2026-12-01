import 'dart:io';

import 'local_network_interfaces.dart';
import 'windows_network_adapter_info.dart';

/// 已关联的监听候选，不代表已选定的网络或已验证可达的连接地址。
class WindowsNetworkCandidate {
  const WindowsNetworkCandidate._({
    required this.networkInterface,
    required this.adapter,
    required this.address,
    required this.interfaceIndex,
  });

  final LocalNetworkInterface networkInterface;
  final WindowsNetworkAdapterInfo adapter;
  final InterfaceAddress address;

  /// 当前地址族的实际接口索引，与 Dart 合并网卡时使用的索引分开保存。
  final int interfaceIndex;

  /// 链路本地 IPv6 地址转换时须使用该网卡的作用域信息。
  bool get requiresScope {
    if (address.type != InternetAddressType.IPv6) return false;
    // 按完整 fe80::/10 前缀判断，避免 SDK 边界差异影响作用域与优先级。
    final bytes = address.rawAddress;
    return bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80;
  }

  /// 转为可传入 HTTP 服务的 SDK 地址对象，不触发绑定或修改原候选。
  InternetAddress get bindAddress {
    // 从字节重建，避免继承旧作用域，原候选仍保留接口前缀等信息。
    final numeric = InternetAddress.fromRawAddress(
      address.rawAddress,
      type: address.type,
    );
    if (!requiresScope) return numeric;
    if (interfaceIndex <= 0 || interfaceIndex > 0xffffffff) {
      throw StateError('IPv6 作用域的网卡索引无效');
    }
    try {
      // 这里是原始地址，不是 URI，作用域前使用 %，不做 %25 编码。
      return InternetAddress(
        '${numeric.address}%$interfaceIndex',
        type: InternetAddressType.IPv6,
      );
    } on ArgumentError {
      throw StateError('无法为链路本地 IPv6 地址设置网卡作用域');
    }
  }
}

/// 并行读取 Dart 地址与 Windows 网卡信息，按系统索引关联，不靠显示名猜测。
class WindowsNetworkCandidates {
  WindowsNetworkCandidates({
    Future<List<LocalNetworkInterface>> Function()? queryInterfaces,
    Future<List<WindowsNetworkAdapterInfo>> Function()? queryAdapters,
  }) : _queryInterfaces = queryInterfaces ?? LocalNetworkInterfaces().query,
       _queryAdapters =
           queryAdapters ?? WindowsNetworkAdapterInfoReader().query;

  final Future<List<LocalNetworkInterface>> Function() _queryInterfaces;
  final Future<List<WindowsNetworkAdapterInfo>> Function() _queryAdapters;

  Future<List<WindowsNetworkCandidate>> query() async {
    final snapshots = await Future.wait<Object>([
      _queryInterfaces(),
      _queryAdapters(),
    ]);
    final interfaces = snapshots[0] as List<LocalNetworkInterface>;
    final adapters = snapshots[1] as List<WindowsNetworkAdapterInfo>;
    final byIndex = <int, List<WindowsNetworkAdapterInfo>>{};
    final nativeNameCounts = <String, int>{};
    final sourceIndexCounts = <int, int>{};
    for (final adapter in adapters) {
      // Dart 的 Windows 枚举对所有地址优先使用 Ipv6IfIndex，非零时不使用 IfIndex。
      final index = adapter.ipv6Index != 0
          ? adapter.ipv6Index
          : adapter.ipv4Index;
      if (index > 0) (byIndex[index] ??= []).add(adapter);
      nativeNameCounts.update(
        adapter.friendlyName,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    for (final interface in interfaces) {
      sourceIndexCounts.update(
        interface.index,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }

    final result = <WindowsNetworkCandidate>[];
    for (final interface in interfaces) {
      final matches = byIndex[interface.index];
      if (interface.index <= 0 ||
          sourceIndexCounts[interface.index] != 1 ||
          matches == null ||
          matches.length != 1) {
        continue;
      }
      final adapter = matches.single;
      // Dart 按显示名合并地址，重复显示名可能使不同接口的地址混在同一记录中。
      // 名称仅用于检测这种歧义，不作为匹配依据或回退规则。
      if ((nativeNameCounts[interface.name] ?? 0) > 1 ||
          (nativeNameCounts[adapter.friendlyName] ?? 0) > 1) {
        continue;
      }
      if (adapter.status != WindowsAdapterStatus.up ||
          (adapter.type != WindowsAdapterType.ethernet &&
              adapter.type != WindowsAdapterType.wifi)) {
        continue;
      }
      for (final address in interface.addresses) {
        final index = switch (address.type) {
          InternetAddressType.IPv4 => adapter.ipv4Index,
          InternetAddressType.IPv6 => adapter.ipv6Index,
          _ => 0,
        };
        if (index <= 0) continue;
        result.add(
          WindowsNetworkCandidate._(
            networkInterface: interface,
            adapter: adapter,
            address: address,
            interfaceIndex: index,
          ),
        );
      }
    }
    // 沿用查询顺序，不将第一条候选当成自动选择结果。
    return List.unmodifiable(result);
  }
}
