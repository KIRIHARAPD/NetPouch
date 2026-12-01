import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/platform/windows_network_adapter_info.dart';
import 'package:win32/win32.dart' as win32;

void fill(
  Pointer<win32.IP_ADAPTER_ADDRESSES_LH> pointer, {
  int ipv4Index = 12,
  int ipv6Index = 18,
  int type = 6,
  int status = 1,
}) {
  final adapter = pointer.ref;
  adapter.Length = sizeOf<win32.IP_ADAPTER_ADDRESSES_LH>();
  adapter.IfIndex = ipv4Index;
  adapter.Ipv6IfIndex = ipv6Index;
  adapter.IfType = type;
  adapter.OperStatus = win32.IF_OPER_STATUS(status);
  adapter.Next = nullptr;
}

void main() {
  test('复制网卡标识、中文名称、双栈索引与原始系统类型状态', () async {
    final arena = Arena();
    addTearDown(arena.releaseAll);
    final reader = WindowsNetworkAdapterInfoReader(
      query: (family, flags, buffer, size) {
        expect(family, 0);
        expect(flags.has(win32.GAA_FLAG_INCLUDE_ALL_INTERFACES), true);
        expect(flags.has(win32.GAA_FLAG_SKIP_UNICAST), true);
        expect(flags.has(win32.GAA_FLAG_SKIP_FRIENDLY_NAME), false);
        fill(buffer!);
        buffer.ref.AdapterName = win32.PSTR(
          '{网卡标识}'.toNativeUtf8(allocator: arena),
        );
        buffer.ref.FriendlyName = win32.PWSTR(
          '家庭有线网络'.toNativeUtf16(allocator: arena),
        );
        return win32.NO_ERROR;
      },
    );
    final result = await reader.query();
    // 缓冲区及额外字符串均释放后，返回值仍是有效 Dart 数据。
    arena.releaseAll();
    expect(result.single.adapterName, '{网卡标识}');
    expect(result.single.friendlyName, '家庭有线网络');
    expect(result.single.ipv4Index, 12);
    expect(result.single.ipv6Index, 18);
    expect(result.single.interfaceTypeValue, 6);
    expect(result.single.operStatusValue, 1);
    expect(result.single.type, WindowsAdapterType.ethernet);
    expect(result.single.status, WindowsAdapterStatus.up);
    expect(() => result.clear(), throwsUnsupportedError);
  });

  test('按系统代码映射类型与全部运行状态，未知值保留原数值', () async {
    const types = [6, 71, 23, 24, 131, 999, 999];
    const statuses = [1, 2, 3, 4, 5, 6, 7];
    final result = await WindowsNetworkAdapterInfoReader(
      query: (family, flags, buffer, size) {
        for (var i = 0; i < types.length; i++) {
          final current = buffer! + i;
          fill(current, type: types[i], status: statuses[i]);
          if (i < types.length - 1) current.ref.Next = current + 1;
        }
        return win32.NO_ERROR;
      },
    ).query();
    expect(result.map((adapter) => adapter.type), [
      WindowsAdapterType.ethernet,
      WindowsAdapterType.wifi,
      WindowsAdapterType.ppp,
      WindowsAdapterType.loopback,
      WindowsAdapterType.tunnel,
      WindowsAdapterType.other,
      WindowsAdapterType.other,
    ]);
    expect(result.map((adapter) => adapter.status), [
      WindowsAdapterStatus.up,
      WindowsAdapterStatus.down,
      WindowsAdapterStatus.testing,
      WindowsAdapterStatus.unknown,
      WindowsAdapterStatus.dormant,
      WindowsAdapterStatus.notPresent,
      WindowsAdapterStatus.lowerLayerDown,
    ]);
    expect(result.last.interfaceTypeValue, 999);
  });

  test('IPv6 独有网卡保留零 IPv4 索引，未来状态代码映射为未知', () async {
    final arena = Arena();
    addTearDown(arena.releaseAll);
    final result = await WindowsNetworkAdapterInfoReader(
      query: (family, flags, buffer, size) {
        fill(buffer!, ipv4Index: 0, ipv6Index: 42, type: 71, status: 999);
        buffer.ref.FriendlyName = win32.PWSTR(
          '名称包含 VPN 字样'.toNativeUtf16(allocator: arena),
        );
        return win32.NO_ERROR;
      },
    ).query();
    expect(result.single.ipv4Index, 0);
    expect(result.single.ipv6Index, 42);
    expect(result.single.type, WindowsAdapterType.wifi);
    expect(result.single.status, WindowsAdapterStatus.unknown);
    expect(result.single.operStatusValue, 999);
  });

  test('缓冲区不足时按系统所需大小重新分配并查询', () async {
    final capacities = <int>[];
    final result = await WindowsNetworkAdapterInfoReader(
      query: (family, flags, buffer, size) {
        capacities.add(size.value);
        if (capacities.length == 1) {
          size.value = 30 * 1024;
          return win32.ERROR_BUFFER_OVERFLOW;
        }
        fill(buffer!);
        return win32.NO_ERROR;
      },
    ).query();
    expect(capacities, [15 * 1024, 30 * 1024]);
    expect(result.single.ipv4Index, 12);
  });

  test('系统无网卡数据时返回空列表', () async {
    final result = await WindowsNetworkAdapterInfoReader(
      query: (_, flags, buffer, size) => win32.ERROR_NO_DATA,
    ).query();
    expect(result, isEmpty);
  });

  test('系统错误返回中文异常和错误码，后续查询仍可重试', () async {
    var calls = 0;
    final reader = WindowsNetworkAdapterInfoReader(
      query: (_, flags, buffer, size) {
        calls++;
        return calls == 1 ? 5 : win32.ERROR_NO_DATA;
      },
    );
    await expectLater(
      reader.query(),
      throwsA(
        isA<WindowsNetworkAdapterQueryException>()
            .having((error) => error.errorCode, '系统错误码', 5)
            .having(
              (error) => error.toString(),
              '中文说明',
              '无法读取 Windows 网卡信息（系统错误码：5）',
            ),
      ),
    );
    expect(await reader.query(), isEmpty);
    expect(calls, 2);
  });

  test('连续要求扩容时最多查询三次，避免无限重试', () async {
    var calls = 0;
    final reader = WindowsNetworkAdapterInfoReader(
      query: (_, flags, buffer, size) {
        calls++;
        size.value *= 2;
        return win32.ERROR_BUFFER_OVERFLOW;
      },
    );
    await expectLater(
      reader.query(),
      throwsA(
        isA<WindowsNetworkAdapterQueryException>().having(
          (error) => error.message,
          '中文说明',
          contains('网络配置持续变化'),
        ),
      ),
    );
    expect(calls, 3);
  });

  test('拒绝无效扩容大小及超出上限的缓冲区请求', () async {
    for (final requiredBytes in [0, 15 * 1024, 17 * 1024 * 1024]) {
      var calls = 0;
      final reader = WindowsNetworkAdapterInfoReader(
        query: (_, flags, buffer, size) {
          calls++;
          size.value = requiredBytes;
          return win32.ERROR_BUFFER_OVERFLOW;
        },
      );
      await expectLater(
        reader.query(),
        throwsA(isA<WindowsNetworkAdapterQueryException>()),
      );
      expect(calls, 1);
    }
  });

  test('记录链循环、越界或结构长度不足时停止解析', () async {
    for (var scenario = 0; scenario < 3; scenario++) {
      final reader = WindowsNetworkAdapterInfoReader(
        query: (_, flags, buffer, size) {
          fill(buffer!);
          if (scenario == 0) buffer.ref.Next = buffer;
          if (scenario == 1) buffer.ref.Next = buffer + 1000;
          if (scenario == 2) buffer.ref.Length = 1;
          return win32.NO_ERROR;
        },
      );
      await expectLater(
        reader.query(),
        throwsA(isA<WindowsNetworkAdapterQueryException>()),
      );
    }
  });

  test('每次重新查询，空名称及后续网卡变更不会修改旧快照', () async {
    var index = 1;
    final reader = WindowsNetworkAdapterInfoReader(
      query: (_, flags, buffer, size) {
        fill(buffer!, ipv4Index: index++);
        return win32.NO_ERROR;
      },
    );
    final first = await reader.query();
    final second = await reader.query();
    expect(first.single.ipv4Index, 1);
    expect(second.single.ipv4Index, 2);
    expect(first.single.adapterName, '');
    expect(first.single.friendlyName, '');
  });

  test('真实 Windows 查询在后台完成并返回不含原生指针的快照', () async {
    final result = await WindowsNetworkAdapterInfoReader().query();
    for (final adapter in result) {
      expect(adapter.ipv4Index, greaterThanOrEqualTo(0));
      expect(adapter.ipv6Index, greaterThanOrEqualTo(0));
      expect(adapter.interfaceTypeValue, greaterThanOrEqualTo(0));
    }
    expect(() => result.clear(), throwsUnsupportedError);
  }, skip: !Platform.isWindows);
}
