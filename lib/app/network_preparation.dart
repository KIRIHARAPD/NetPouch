import 'dart:io';

import '../platform/windows_network_candidates.dart';
import '../platform/windows_network_selection.dart';

enum NetworkPreparationStatus {
  ready,
  unavailable,
  interfaceRequired,
  selectedInterfaceUnavailable,
  addressRequired,
  selectedAddressUnavailable,
  failed,
}

/// 启动前的网络配置快照，准备完成不表示已经监听或被其他终端发现。
class NetworkPreparationResult {
  const NetworkPreparationResult._(
    this.status, {
    this.selection,
    this.selectedInterface,
    this.candidate,
    this.bindAddress,
    this.error,
  });

  final NetworkPreparationStatus status;
  final WindowsNetworkSelection? selection;
  final WindowsNetworkOption? selectedInterface;
  final WindowsNetworkCandidate? candidate;
  final InternetAddress? bindAddress;
  final Object? error;

  String get message => switch (status) {
    NetworkPreparationStatus.ready => '网络配置已准备好',
    NetworkPreparationStatus.unavailable => '未找到可用网卡',
    NetworkPreparationStatus.interfaceRequired => '发现多张可用网卡，尚未确定共享网络',
    NetworkPreparationStatus.selectedInterfaceUnavailable => '所选网卡当前不可用，请重新选择',
    NetworkPreparationStatus.addressRequired => '当前网卡有多个可用地址，尚未确定共享地址',
    NetworkPreparationStatus.selectedAddressUnavailable => '所选地址当前不可用，请重新选择',
    NetworkPreparationStatus.failed => '无法准备局域网网络，请重试',
  };
}

/// 默认使用 Windows 查询实现，其他平台后续通过各自适配器接入。
class NetworkPreparation {
  NetworkPreparation({
    Future<List<WindowsNetworkCandidate>> Function()? queryCandidates,
  }) : _queryCandidates = queryCandidates ?? _queryWindowsCandidates;

  final Future<List<WindowsNetworkCandidate>> Function() _queryCandidates;

  /// 每次重新查询和选择，不复用上次准备成功的地址作为失败回退。
  Future<NetworkPreparationResult> prepare({
    String? adapterName,
    InternetAddress? address,
  }) async {
    WindowsNetworkSelection? selection;
    WindowsNetworkOption? selectedInterface;
    try {
      if (address != null && adapterName == null) {
        throw ArgumentError('选择监听地址时必须指定网卡');
      }
      selection = WindowsNetworkSelection.fromCandidates(
        await _queryCandidates(),
      );
      if (adapterName != null) {
        // 每次按系统标识重新匹配，不沿用旧地址或索引，也不改选其他网卡。
        final matches = selection.options
            .where((option) => option.adapter.adapterName == adapterName)
            .toList();
        if (matches.length != 1) {
          return NetworkPreparationResult._(
            NetworkPreparationStatus.selectedInterfaceUnavailable,
            selection: selection,
          );
        }
        selectedInterface = matches.single;
      } else {
        switch (selection.status) {
          case WindowsNetworkSelectionStatus.unavailable:
            return NetworkPreparationResult._(
              NetworkPreparationStatus.unavailable,
              selection: selection,
            );
          case WindowsNetworkSelectionStatus.requiresSelection:
            return NetworkPreparationResult._(
              NetworkPreparationStatus.interfaceRequired,
              selection: selection,
            );
          case WindowsNetworkSelectionStatus.singleInterface:
            selectedInterface = selection.singleOption!;
        }
      }
      final addresses = selectedInterface.addressSelection;
      WindowsNetworkCandidate? candidate;
      if (address != null) {
        // 地址族及原始字节决定是否匹配；旧 IPv6 作用域不参与匹配，绑定时重新计算。
        final bytes = address.rawAddress.join(',');
        final matches = addresses.preferredCandidates
            .where(
              (candidate) =>
                  candidate.address.type == address.type &&
                  candidate.address.rawAddress.join(',') == bytes,
            )
            .toList();
        if (matches.length != 1) {
          return NetworkPreparationResult._(
            NetworkPreparationStatus.selectedAddressUnavailable,
            selection: selection,
            selectedInterface: selectedInterface,
          );
        }
        candidate = matches.single;
      } else if (addresses.status ==
          WindowsAddressSelectionStatus.requiresSelection) {
        return NetworkPreparationResult._(
          NetworkPreparationStatus.addressRequired,
          selection: selection,
          selectedInterface: selectedInterface,
        );
      }
      candidate ??= addresses.singleCandidate!;
      final bindAddress = candidate.bindAddress;
      return NetworkPreparationResult._(
        NetworkPreparationStatus.ready,
        selection: selection,
        selectedInterface: selectedInterface,
        candidate: candidate,
        bindAddress: bindAddress,
      );
    } catch (error) {
      // 查询或转换失败时保留原因，不把故障当成无网卡，也不隐式绑定回环地址。
      return NetworkPreparationResult._(
        NetworkPreparationStatus.failed,
        selection: selection,
        selectedInterface: selectedInterface,
        error: error,
      );
    }
  }
}

Future<List<WindowsNetworkCandidate>> _queryWindowsCandidates() {
  if (!Platform.isWindows) throw UnsupportedError('当前平台暂未接入网络准备查询');
  return WindowsNetworkCandidates().query();
}
