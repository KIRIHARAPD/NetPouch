import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/protocol/local_http_server.dart';
import 'package:netpouch/core/protocol/terminal_metadata.dart';
import 'package:netpouch/platform/local_network_interfaces.dart';
import 'package:netpouch/platform/windows_network_adapter_info.dart';
import 'package:netpouch/platform/windows_network_candidates.dart';

import 'local_network_interfaces_test.dart' show TestAddress;

LocalNetworkInterface local(
  int index,
  List<String> addresses, {
  String? name,
}) => LocalNetworkInterface(
  name: name ?? '网卡-$index',
  index: index,
  addresses: [for (final address in addresses) TestAddress(address)],
);

WindowsNetworkAdapterInfo adapter(
  int ipv4, {
  int ipv6 = 0,
  int type = 6,
  int status = 1,
  String? name,
}) => WindowsNetworkAdapterInfo(
  adapterName: '标识-$ipv4-$ipv6',
  friendlyName: name ?? '网卡-$ipv4',
  ipv4Index: ipv4,
  ipv6Index: ipv6,
  interfaceTypeValue: type,
  operStatusValue: status,
);

WindowsNetworkCandidates reader(
  List<LocalNetworkInterface> interfaces,
  List<WindowsNetworkAdapterInfo> adapters,
) => WindowsNetworkCandidates(
  queryInterfaces: () async => interfaces,
  queryAdapters: () async => adapters,
);

void main() {
  test('IPv4 和普通 IPv6 转为 SDK 监听地址，保留地址族和原始字节', () async {
    final candidates = await reader(
      [
        local(18, ['192.168.1.12', 'fd12::12']),
      ],
      [adapter(12, ipv6: 18)],
    ).query();
    for (final candidate in candidates) {
      final bound = candidate.bindAddress;
      expect(bound.type, candidate.address.type);
      expect(bound.rawAddress, candidate.address.rawAddress);
      expect(bound.address, candidate.address.address);
      expect(bound.address.contains('%'), false);
    }
  });

  test('相同链路本地地址使用各自 IPv6 索引，丢弃原地址中的旧作用域', () async {
    final candidates = await reader(
      [
        local(12, ['fe80::1234%99']),
        local(25, ['fe80::1234%99']),
      ],
      [adapter(7, ipv6: 12), adapter(8, ipv6: 25)],
    ).query();
    expect(candidates.map((candidate) => candidate.bindAddress.address), [
      'fe80::1234%12',
      'fe80::1234%25',
    ]);
    for (final candidate in candidates) {
      expect(candidate.address.address, 'fe80::1234%99');
      expect(candidate.bindAddress.rawAddress, candidate.address.rawAddress);
      expect(candidate.bindAddress.type, InternetAddressType.IPv6);
    }
  });

  test('原作用域已正确时不重复拼接，重复转换不修改候选', () async {
    final candidate = (await reader(
      [
        local(12, ['fe80::1%12']),
      ],
      [adapter(12, ipv6: 12)],
    ).query()).single;
    expect(candidate.bindAddress.address, 'fe80::1%12');
    expect(candidate.bindAddress.address, 'fe80::1%12');
    expect(candidate.address.address, 'fe80::1%12');
    expect(candidate.interfaceIndex, 12);
  });

  test('无法表示为 Windows 作用域索引时提供中文异常', () async {
    const invalidIndex = 0x100000000;
    final candidate = (await reader(
      [
        local(invalidIndex, ['fe80::1']),
      ],
      [adapter(0, ipv6: invalidIndex)],
    ).query()).single;
    expect(
      () => candidate.bindAddress,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          '异常说明',
          'IPv6 作用域的网卡索引无效',
        ),
      ),
    );
  });

  test('转换结果可直接交给 HTTP 服务，双栈回环均能完成真实请求', () async {
    // 用替代查询提供回环记录，仅验证地址转换与 HTTP 的衔接，不开放局域网。
    final candidates = await reader(
      [
        local(12, ['127.0.0.2', '::1']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    for (final candidate in candidates) {
      final server = LocalHttpServer(
        bindAddress: candidate.bindAddress,
        metadataProvider: () => TerminalMetadata(
          terminalId: '919108f7-52d1-4320-9bac-f847db4148a8',
          name: '测试终端',
          platform: PeerPlatform.windows,
        ),
      );
      addTearDown(server.stop);
      final address = await server.start();
      final response = await (await client.getUrl(
        Uri(
          scheme: 'http',
          host: address.host,
          port: address.port,
          path: '/v1/terminal',
        ),
      )).close();
      expect(response.statusCode, HttpStatus.ok);
      expect(
        jsonDecode(await response.transform(utf8.decoder).join())['name'],
        '测试终端',
      );
      await server.stop();
    }
  });

  test('按 Dart 统一索引匹配网卡，再保留各地址族实际索引与原地址对象', () async {
    final source = local(18, ['192.168.1.12', 'fd12::12']);
    final metadata = adapter(12, ipv6: 18);
    final result = await reader([source], [metadata]).query();
    expect(result.map((candidate) => candidate.interfaceIndex), [12, 18]);
    expect(result.first.networkInterface, same(source));
    expect(result.first.adapter, same(metadata));
    expect(result.first.address, same(source.addresses.first));
    expect(result.last.address, same(source.addresses.last));
    expect(result.every((candidate) => !candidate.requiresScope), true);
  });

  test('存在 IPv6 统一索引时，不按 IPv4 索引回退匹配其他来源记录', () async {
    final result = await reader(
      [
        local(12, ['192.168.1.12']),
      ],
      [adapter(12, ipv6: 18)],
    ).query();
    expect(result, isEmpty);
  });

  test('仅 IPv4 网卡使用 IPv4 统一索引，不替 IPv6 地址借用索引', () async {
    final result = await reader(
      [
        local(12, ['192.168.1.12', 'fd12::12']),
      ],
      [adapter(12)],
    ).query();
    expect(result.single.address.type, InternetAddressType.IPv4);
    expect(result.single.interfaceIndex, 12);
  });

  test('仅 IPv6 网卡保留 IPv6 地址，不替 IPv4 地址借用索引', () async {
    final result = await reader(
      [
        local(18, ['192.168.1.12', 'fd12::12']),
      ],
      [adapter(0, ipv6: 18)],
    ).query();
    expect(result.single.address.type, InternetAddressType.IPv6);
    expect(result.single.interfaceIndex, 18);
  });

  test('只保留运行中的有线及 Wi-Fi，其他类型或状态均不进入候选', () async {
    const configurations = [
      (6, 1),
      (71, 1),
      (23, 1),
      (24, 1),
      (131, 1),
      (999, 1),
      (6, 2),
      (71, 4),
      (6, 5),
      (6, 999),
    ];
    final result = await reader(
      [
        for (var i = 0; i < configurations.length; i++)
          local(i + 1, ['192.168.1.${i + 1}']),
      ],
      [
        for (var i = 0; i < configurations.length; i++)
          adapter(
            i + 1,
            type: configurations[i].$1,
            status: configurations[i].$2,
          ),
      ],
    ).query();
    expect(result.map((candidate) => candidate.interfaceIndex), [1, 2]);
  });

  test('同一统一索引对应多条原生记录时不因其中一条可用就选择它', () async {
    final result = await reader(
      [
        local(12, ['192.168.1.12']),
      ],
      [adapter(12), adapter(12, status: 2, name: '另一条记录')],
    ).query();
    expect(result, isEmpty);
  });

  test('来源重复索引或索引无效时不关联', () async {
    final result = await reader(
      [
        local(12, ['192.168.1.12']),
        local(12, ['192.168.1.13'], name: '第二张网卡'),
        local(0, ['192.168.1.14']),
        local(-1, ['192.168.1.15']),
      ],
      [adapter(12), adapter(0), adapter(-1)],
    ).query();
    expect(result, isEmpty);
  });

  test('原生显示名重复时跳过，避免 Dart 已按名称混合其他网卡地址', () async {
    final result = await reader(
      [
        local(12, ['192.168.1.12', '192.168.2.13']),
      ],
      [adapter(12, name: '重复名称'), adapter(99, name: '重复名称')],
    ).query();
    expect(result, isEmpty);
  });

  test('名称相同但索引未匹配时不回退按名称关联', () async {
    final result = await reader(
      [
        local(12, ['192.168.1.12']),
      ],
      [adapter(99, name: '网卡-12')],
    ).query();
    expect(result, isEmpty);
  });

  test('名称不同仍按唯一索引关联，不根据名称猜测 VPN 或优先级', () async {
    final result = await reader(
      [
        local(12, ['192.168.1.12'], name: '旧名称'),
      ],
      [adapter(12, name: '名称含 VPN 的有线网卡')],
    ).query();
    expect(result.single.adapter.type, WindowsAdapterType.ethernet);
    expect(result.single.networkInterface.name, '旧名称');
  });

  test('不同接口的链路本地 IPv6 地址分别保留，并标记需要作用域', () async {
    final result = await reader(
      [
        local(12, ['fe80::1234']),
        local(18, ['fe80::1234']),
      ],
      [adapter(12, ipv6: 12), adapter(18, ipv6: 18)],
    ).query();
    expect(result.map((candidate) => candidate.interfaceIndex), [12, 18]);
    expect(result.every((candidate) => candidate.requiresScope), true);
  });

  test('返回列表不可修改，每次重新查询，未匹配或空数据返回空列表', () async {
    var calls = 0;
    final source = WindowsNetworkCandidates(
      queryInterfaces: () async {
        calls++;
        return calls == 1
            ? [
                local(12, ['192.168.1.12']),
              ]
            : [];
      },
      queryAdapters: () async => [adapter(12)],
    );
    final first = await source.query();
    expect(first, hasLength(1));
    expect(() => first.clear(), throwsUnsupportedError);
    expect(await source.query(), isEmpty);
    expect(calls, 2);
    expect(first.single.interfaceIndex, 12);
    expect(
      await reader([
        local(12, ['192.168.1.12']),
      ], []).query(),
      isEmpty,
    );
  });

  test('查询失败保留原始中文异常，不将失败伪装为空候选', () async {
    final failure = LocalNetworkInterfacesException(StateError('模拟系统查询失败'));
    final source = WindowsNetworkCandidates(
      queryInterfaces: () async => throw failure,
      queryAdapters: () async => [],
    );
    await expectLater(source.query(), throwsA(same(failure)));
    const nativeFailure = WindowsNetworkAdapterQueryException(
      '模拟 Windows 查询失败',
      errorCode: 5,
    );
    await expectLater(
      WindowsNetworkCandidates(
        queryInterfaces: () async => [],
        queryAdapters: () async => throw nativeFailure,
      ).query(),
      throwsA(same(nativeFailure)),
    );
  });

  test('当前 Windows 的 Dart 统一索引与原生唯一同名网卡信息一致', () async {
    final interfaces = await LocalNetworkInterfaces().query();
    final adapters = await WindowsNetworkAdapterInfoReader().query();
    for (final interface in interfaces) {
      final sameName = adapters
          .where((adapter) => adapter.friendlyName == interface.name)
          .toList();
      if (sameName.length != 1) continue;
      final adapter = sameName.single;
      expect(
        interface.index,
        adapter.ipv6Index != 0 ? adapter.ipv6Index : adapter.ipv4Index,
      );
    }
  }, skip: !Platform.isWindows);

  test('真实 Windows 候选查询只返回已关联的运行中有线或 Wi-Fi 地址', () async {
    final result = await WindowsNetworkCandidates().query();
    for (final candidate in result) {
      expect(candidate.adapter.status, WindowsAdapterStatus.up);
      expect(
        candidate.adapter.type,
        anyOf(WindowsAdapterType.ethernet, WindowsAdapterType.wifi),
      );
      expect(candidate.interfaceIndex, greaterThan(0));
      expect(candidate.address.isLoopback, false);
      final bindAddress = candidate.bindAddress;
      expect(bindAddress.rawAddress, candidate.address.rawAddress);
      if (candidate.requiresScope) {
        expect(
          bindAddress.address.endsWith('%${candidate.interfaceIndex}'),
          true,
        );
      } else {
        expect(bindAddress.address.contains('%'), false);
      }
    }
  }, skip: !Platform.isWindows);
}
