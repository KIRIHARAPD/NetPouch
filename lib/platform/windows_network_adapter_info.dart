import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

enum WindowsAdapterType { ethernet, wifi, ppp, loopback, tunnel, other }

enum WindowsAdapterStatus {
  up,
  down,
  testing,
  unknown,
  dormant,
  notPresent,
  lowerLayerDown,
}

/// 只保存复制后的 Dart 数据，不持有系统查询缓冲区中的指针。
class WindowsNetworkAdapterInfo {
  const WindowsNetworkAdapterInfo({
    required this.adapterName,
    required this.friendlyName,
    required this.ipv4Index,
    required this.ipv6Index,
    required this.interfaceTypeValue,
    required this.operStatusValue,
  });

  final String adapterName;
  final String friendlyName;
  final int ipv4Index;
  final int ipv6Index;
  final int interfaceTypeValue;
  final int operStatusValue;

  // 使用系统 IANA 类型代码，不根据网卡名称猜测类型或 VPN 身份。
  WindowsAdapterType get type => switch (interfaceTypeValue) {
    6 => WindowsAdapterType.ethernet,
    71 => WindowsAdapterType.wifi,
    23 => WindowsAdapterType.ppp,
    24 => WindowsAdapterType.loopback,
    131 => WindowsAdapterType.tunnel,
    _ => WindowsAdapterType.other,
  };

  WindowsAdapterStatus get status => switch (operStatusValue) {
    1 => WindowsAdapterStatus.up,
    2 => WindowsAdapterStatus.down,
    3 => WindowsAdapterStatus.testing,
    5 => WindowsAdapterStatus.dormant,
    6 => WindowsAdapterStatus.notPresent,
    7 => WindowsAdapterStatus.lowerLayerDown,
    _ => WindowsAdapterStatus.unknown,
  };
}

/// 保留原生错误码供诊断，界面展示使用中文说明。
class WindowsNetworkAdapterQueryException implements Exception {
  const WindowsNetworkAdapterQueryException(this.message, {this.errorCode});

  final String message;
  final int? errorCode;

  @override
  String toString() =>
      errorCode == null ? message : '$message（系统错误码：$errorCode）';
}

typedef WindowsAdaptersAddressesCall = int Function(
  int family,
  win32.GET_ADAPTERS_ADDRESSES_FLAGS flags,
  Pointer<win32.IP_ADAPTER_ADDRESSES_LH>? buffer,
  Pointer<Uint32> size,
);

/// 在后台隔离区查询网卡；复制结果后释放原生缓冲区，不把指针交给界面。
class WindowsNetworkAdapterInfoReader {
  WindowsNetworkAdapterInfoReader({this._query});

  // 可替换系统调用边界，用于验证缓冲区重试与数据转换。
  final WindowsAdaptersAddressesCall? _query;

  Future<List<WindowsNetworkAdapterInfo>> query() async {
    final query = _query;
    if (query != null) return _readAdapters(query);
    // 系统 API 是同步调用，在后台 isolate 执行，避免占用界面线程。
    return Isolate.run(_querySystemAdapters);
  }
}

List<WindowsNetworkAdapterInfo> _querySystemAdapters() {
  if (!Platform.isWindows) throw UnsupportedError('此网卡信息查询仅支持 Windows');
  return _readAdapters(win32.GetAdaptersAddresses);
}

List<WindowsNetworkAdapterInfo> _readAdapters(
  WindowsAdaptersAddressesCall query,
) {
  final size = calloc<Uint32>();
  var capacity = 15 * 1024;
  final flags =
      win32.GAA_FLAG_INCLUDE_ALL_INTERFACES |
      win32.GAA_FLAG_SKIP_UNICAST |
      win32.GAA_FLAG_SKIP_ANYCAST |
      win32.GAA_FLAG_SKIP_MULTICAST |
      win32.GAA_FLAG_SKIP_DNS_SERVER;
  try {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (capacity < sizeOf<win32.IP_ADAPTER_ADDRESSES_LH>() ||
          capacity > 16 * 1024 * 1024) {
        throw const WindowsNetworkAdapterQueryException('系统要求的网卡查询缓冲区大小无效或过大');
      }
      final buffer = calloc<Uint8>(capacity)
          .cast<win32.IP_ADAPTER_ADDRESSES_LH>();
      try {
        size.value = capacity;
        final status = query(0, flags, buffer, size);
        if (status == win32.ERROR_NO_DATA) return const [];
        if (status == win32.ERROR_BUFFER_OVERFLOW) {
          if (size.value <= capacity) {
            throw const WindowsNetworkAdapterQueryException(
              '系统未返回有效的网卡缓冲区扩容大小',
            );
          }
          capacity = size.value;
          continue;
        }
        if (status != win32.NO_ERROR) {
          throw WindowsNetworkAdapterQueryException(
            '无法读取 Windows 网卡信息',
            errorCode: status,
          );
        }
        return _copyAdapters(buffer, capacity);
      } finally {
        calloc.free(buffer);
      }
    }
    throw const WindowsNetworkAdapterQueryException('网络配置持续变化，网卡查询未完成，请重试');
  } finally {
    calloc.free(size);
  }
}

List<WindowsNetworkAdapterInfo> _copyAdapters(
  Pointer<win32.IP_ADAPTER_ADDRESSES_LH> buffer,
  int capacity,
) {
  final result = <WindowsNetworkAdapterInfo>[];
  final seen = <int>{};
  var current = buffer;
  while (current != nullptr) {
    if (current.address < buffer.address ||
        current.address + sizeOf<win32.IP_ADAPTER_ADDRESSES_LH>() >
            buffer.address + capacity ||
        !seen.add(current.address)) {
      throw const WindowsNetworkAdapterQueryException('Windows 网卡记录链无效');
    }
    final adapter = current.ref;
    if (adapter.Length < sizeOf<win32.IP_ADAPTER_ADDRESSES_LH>()) {
      throw const WindowsNetworkAdapterQueryException('Windows 网卡记录长度不足');
    }
    result.add(
      WindowsNetworkAdapterInfo(
        adapterName: adapter.AdapterName.address == 0
            ? ''
            : adapter.AdapterName.toDartString(),
        friendlyName: adapter.FriendlyName.address == 0
            ? ''
            : adapter.FriendlyName.toDartString(),
        ipv4Index: adapter.IfIndex,
        ipv6Index: adapter.Ipv6IfIndex,
        interfaceTypeValue: adapter.IfType,
        operStatusValue: adapter.OperStatus,
      ),
    );
    current = adapter.Next;
  }
  return List.unmodifiable(result);
}
