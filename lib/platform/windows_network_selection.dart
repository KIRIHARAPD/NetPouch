import 'dart:io';

import 'windows_network_adapter_info.dart';
import 'windows_network_candidates.dart';

enum WindowsNetworkSelectionStatus {
  unavailable,
  singleInterface,
  requiresSelection,
}

enum WindowsAddressSelectionStatus { singleAddress, requiresSelection }

/// 所选网卡中最高优先级的去重地址；同级多地址仍须明确选择。
class WindowsAddressSelection {
  WindowsAddressSelection._(Iterable<WindowsNetworkCandidate> candidates)
    : preferredCandidates = List.unmodifiable(candidates);

  final List<WindowsNetworkCandidate> preferredCandidates;

  WindowsAddressSelectionStatus get status => preferredCandidates.length == 1
      ? WindowsAddressSelectionStatus.singleAddress
      : WindowsAddressSelectionStatus.requiresSelection;

  WindowsNetworkCandidate? get singleCandidate =>
      preferredCandidates.length == 1 ? preferredCandidates.single : null;
}

/// 同一张网卡下的全部监听地址候选，保留双栈及作用域信息。
class WindowsNetworkOption {
  WindowsNetworkOption._(Iterable<WindowsNetworkCandidate> candidates)
    : candidates = List.unmodifiable(candidates);

  final List<WindowsNetworkCandidate> candidates;
  WindowsNetworkAdapterInfo get adapter => candidates.first.adapter;

  /// 此顺序仅是应用的连接偏好，不据此判断家庭局域网或实际可达性。
  WindowsAddressSelection get addressSelection {
    var bestPriority = 4;
    final preferred =
        <(InternetAddressType, int, String), WindowsNetworkCandidate>{};
    for (final candidate in candidates) {
      final address = candidate.address;
      // 非链路本地 IPv4、普通 IPv6、链路本地 IPv4、链路本地 IPv6。
      final linkLocal = address.type == InternetAddressType.IPv6
          ? candidate.requiresScope
          : address.isLinkLocal;
      final priority =
          (linkLocal ? 2 : 0) +
          (address.type == InternetAddressType.IPv4 ? 0 : 1);
      if (priority > bestPriority) continue;
      if (priority < bestPriority) {
        bestPriority = priority;
        preferred.clear();
      }
      // 不用文本形式或前缀长度判断重复，IPv6 作用域由当前网卡索引表达。
      final key = (
        address.type,
        candidate.interfaceIndex,
        address.rawAddress.join(','),
      );
      preferred.putIfAbsent(key, () => candidate);
    }
    return WindowsAddressSelection._(preferred.values);
  }
}

/// 整理一次候选查询的结果，供网卡及地址选择使用，不启动网络服务。
class WindowsNetworkSelection {
  WindowsNetworkSelection._(Iterable<WindowsNetworkOption> options)
    : options = List.unmodifiable(options);

  factory WindowsNetworkSelection.fromCandidates(
    Iterable<WindowsNetworkCandidate> candidates,
  ) {
    final groups = <(String, int, int), List<WindowsNetworkCandidate>>{};
    for (final candidate in candidates) {
      final adapter = candidate.adapter;
      // 显示名不承担关联；索引只用于本次快照，网卡重新查询后须重新整理。
      final key = (adapter.adapterName, adapter.ipv4Index, adapter.ipv6Index);
      (groups[key] ??= []).add(candidate);
    }
    return WindowsNetworkSelection._([
      for (final group in groups.values) WindowsNetworkOption._(group),
    ]);
  }

  /// 沿用来源顺序供展示，不代表优先级或已作出的选择。
  final List<WindowsNetworkOption> options;

  WindowsNetworkSelectionStatus get status => switch (options.length) {
    0 => WindowsNetworkSelectionStatus.unavailable,
    1 => WindowsNetworkSelectionStatus.singleInterface,
    _ => WindowsNetworkSelectionStatus.requiresSelection,
  };

  /// 唯一网卡可供后续处理；多网卡时不回退到第一张。
  WindowsNetworkOption? get singleOption =>
      options.length == 1 ? options.single : null;
}
