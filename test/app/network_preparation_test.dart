import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/platform/windows_network_selection.dart';
import 'package:netpouch/platform/windows_network_adapter_info.dart';
import 'package:netpouch/platform/windows_network_candidates.dart';

import '../platform/windows_network_candidates_test.dart'
    show local, adapter, reader;

Future<List<WindowsNetworkCandidate>> namedNetwork(
  String id,
  int index,
  List<String> addresses, {
  String name = '网络',
}) => reader(
  [local(index, addresses, name: name)],
  [
    WindowsNetworkAdapterInfo(
      adapterName: id,
      friendlyName: name,
      ipv4Index: index,
      ipv6Index: index,
      interfaceTypeValue: 6,
      operStatusValue: 1,
    ),
  ],
).query();

void main() {
  test('同级多地址可明确选择 IPv4，保留其他候选供重新选择', () async {
    final result = await NetworkPreparation(
      queryCandidates: () =>
          namedNetwork('a', 12, ['192.168.1.12', '192.168.1.13']),
    ).prepare(adapterName: 'a', address: InternetAddress('192.168.1.13'));
    expect(result.status, NetworkPreparationStatus.ready);
    expect(result.bindAddress!.address, '192.168.1.13');
    expect(
      result.selectedInterface!.addressSelection.preferredCandidates,
      hasLength(2),
    );
  });

  test('IPv6 文本写法和旧作用域不影响地址匹配，重新绑定使用当前索引', () async {
    var calls = 0;
    final preparation = NetworkPreparation(
      queryCandidates: () => namedNetwork('a', ++calls == 1 ? 12 : 25, [
        'fe80::abcd%77',
        'fe80::2%77',
      ]),
    );
    final request = InternetAddress('fe80:0:0:0:0:0:0:ABCD%99');
    final first = await preparation.prepare(adapterName: 'a', address: request);
    final second = await preparation.prepare(
      adapterName: 'a',
      address: request,
    );
    expect(first.bindAddress!.address, 'fe80::abcd%12');
    expect(second.bindAddress!.address, 'fe80::abcd%25');
    expect(second.status, NetworkPreparationStatus.ready);
  });

  test('地址消失后即使仅剩一个候选也不改选，仍提供新候选', () async {
    final result = await NetworkPreparation(
      queryCandidates: () => namedNetwork('a', 12, ['192.168.1.13']),
    ).prepare(adapterName: 'a', address: InternetAddress('192.168.1.12'));
    expect(result.status, NetworkPreparationStatus.selectedAddressUnavailable);
    expect(result.message, '所选地址当前不可用，请重新选择');
    expect(result.bindAddress, isNull);
    expect(result.candidate, isNull);
    expect(
      result.selectedInterface!.addressSelection.preferredCandidates,
      hasLength(1),
    );
    expect(result.error, isNull);
  });

  test('不能使用其他网卡的同一地址，也不混淆 IPv4 与映射 IPv6', () async {
    final all = [
      ...await namedNetwork('a', 12, ['192.168.1.12']),
      ...await namedNetwork('b', 18, ['192.168.1.13']),
    ];
    final preparation = NetworkPreparation(queryCandidates: () async => all);
    for (final address in ['192.168.1.13', '::ffff:192.168.1.12']) {
      final result = await preparation.prepare(
        adapterName: 'a',
        address: InternetAddress(address),
      );
      expect(
        result.status,
        NetworkPreparationStatus.selectedAddressUnavailable,
      );
      expect(result.bindAddress, isNull);
    }
  });

  test('所选地址退出最高优先级候选时要求重选，不自动绑定其他地址', () async {
    final result = await NetworkPreparation(
      queryCandidates: () => namedNetwork('a', 12, ['fd12::1', '192.168.1.12']),
    ).prepare(adapterName: 'a', address: InternetAddress('fd12::1'));
    expect(result.status, NetworkPreparationStatus.selectedAddressUnavailable);
    expect(result.bindAddress, isNull);
  });

  test('选择地址必须带所属网卡，不根据唯一剩余网卡猜测归属', () async {
    final result = await NetworkPreparation(
      queryCandidates: () => namedNetwork('b', 18, ['192.168.1.12']),
    ).prepare(address: InternetAddress('192.168.1.12'));
    expect(result.status, NetworkPreparationStatus.failed);
    expect(result.error, isA<ArgumentError>());
    expect(result.bindAddress, isNull);
  });

  test('带地址选择的查询失败仍保留原始错误', () async {
    final error = StateError('模拟查询失败');
    final result = await NetworkPreparation(
      queryCandidates: () async => throw error,
    ).prepare(adapterName: 'a', address: InternetAddress('192.168.1.12'));
    expect(result.status, NetworkPreparationStatus.failed);
    expect(result.error, same(error));
    expect(result.bindAddress, isNull);
  });

  test('原网卡消失时优先报告网卡不可用，不到其他网卡匹配旧地址', () async {
    final result = await NetworkPreparation(
      queryCandidates: () => namedNetwork('b', 18, ['192.168.1.12']),
    ).prepare(adapterName: 'a', address: InternetAddress('192.168.1.12'));
    expect(
      result.status,
      NetworkPreparationStatus.selectedInterfaceUnavailable,
    );
    expect(result.selectedInterface, isNull);
    expect(result.bindAddress, isNull);
  });

  test('多网卡可按系统标识选择，保留完整候选快照', () async {
    final all = [
      ...await namedNetwork('a', 12, ['192.168.1.12']),
      ...await namedNetwork('b', 18, ['192.168.2.18']),
    ];
    final result = await NetworkPreparation(queryCandidates: () async => all)
        .prepare(adapterName: 'b');
    expect(result.status, NetworkPreparationStatus.ready);
    expect(result.bindAddress!.address, '192.168.2.18');
    expect(result.selectedInterface!.adapter.adapterName, 'b');
    expect(result.selection!.options, hasLength(2));
  });

  test('重新查询后按相同系统标识使用新索引和地址，不复用旧快照', () async {
    var calls = 0;
    final preparation = NetworkPreparation(
      queryCandidates: () {
        calls++;
        return calls == 1
            ? namedNetwork('a', 12, ['192.168.1.12'])
            : namedNetwork('a', 25, ['fe80::1%99']);
      },
    );
    final first = await preparation.prepare(adapterName: 'a');
    final second = await preparation.prepare(adapterName: 'a');
    expect(second.status, NetworkPreparationStatus.ready);
    expect(second.bindAddress!.address, 'fe80::1%25');
    expect(second.candidate!.interfaceIndex, 25);
    expect(first.bindAddress!.address, '192.168.1.12');
  });

  test('所选网卡消失后即使只剩另一张，也不会自动切换', () async {
    final result = await NetworkPreparation(
      queryCandidates: () => namedNetwork('b', 18, ['192.168.2.18']),
    ).prepare(adapterName: 'a');
    expect(
      result.status,
      NetworkPreparationStatus.selectedInterfaceUnavailable,
    );
    expect(result.message, '所选网卡当前不可用，请重新选择');
    expect(result.selectedInterface, isNull);
    expect(result.bindAddress, isNull);
    expect(result.selection!.options, hasLength(1));
    expect(result.error, isNull);
  });

  test('所有网卡消失时保留所选网卡不可用状态，空标识也不触发自动选择', () async {
    final preparation = NetworkPreparation(queryCandidates: () async => []);
    for (final id in ['a', '']) {
      final result = await preparation.prepare(adapterName: id);
      expect(
        result.status,
        NetworkPreparationStatus.selectedInterfaceUnavailable,
      );
      expect(result.bindAddress, isNull);
    }
  });

  test('显示名不参与选择，名称相同的快照仍按系统标识区分', () async {
    final all = [
      ...await namedNetwork('a', 12, ['192.168.1.12']),
      ...await namedNetwork('b', 18, ['192.168.2.18']),
    ];
    final preparation = NetworkPreparation(queryCandidates: () async => all);
    final result = await preparation.prepare(adapterName: 'a');
    expect(result.status, NetworkPreparationStatus.ready);
    expect(result.bindAddress!.address, '192.168.1.12');
    expect(
      (await preparation.prepare(adapterName: '网络')).status,
      NetworkPreparationStatus.selectedInterfaceUnavailable,
    );
  });

  test('选定网卡仍有同级多地址时继续待选，不改用其他网卡的唯一地址', () async {
    final all = [
      ...await namedNetwork('a', 12, ['192.168.1.12', '192.168.1.13']),
      ...await namedNetwork('b', 18, ['192.168.2.18']),
    ];
    final result = await NetworkPreparation(queryCandidates: () async => all)
        .prepare(adapterName: 'a');
    expect(result.status, NetworkPreparationStatus.addressRequired);
    expect(result.selectedInterface!.adapter.adapterName, 'a');
    expect(
      result.selectedInterface!.addressSelection.preferredCandidates,
      hasLength(2),
    );
    expect(result.bindAddress, isNull);
  });

  test('指定网卡后查询失败仍保留原始错误，不误报为网卡消失', () async {
    final error = StateError('模拟系统查询失败');
    final result = await NetworkPreparation(
      queryCandidates: () async => throw error,
    ).prepare(adapterName: 'a');
    expect(result.status, NetworkPreparationStatus.failed);
    expect(result.error, same(error));
    expect(result.selectedInterface, isNull);
    expect(result.bindAddress, isNull);
  });

  test('同一系统标识对应多组索引时拒绝选择，不取第一组', () async {
    final all = [
      ...await namedNetwork('a', 12, ['192.168.1.12']),
      ...await namedNetwork('a', 18, ['192.168.2.18']),
    ];
    final result = await NetworkPreparation(queryCandidates: () async => all)
        .prepare(adapterName: 'a');
    expect(
      result.status,
      NetworkPreparationStatus.selectedInterfaceUnavailable,
    );
    expect(result.bindAddress, isNull);
    expect(result.selection!.options, hasLength(2));
  });

  test('唯一网卡及优先地址生成准备结果，提供可用于监听的 SDK 地址', () async {
    final candidates = await reader(
      [
        local(12, ['fd12::12', '192.168.1.12']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    final result = await NetworkPreparation(
      queryCandidates: () async => candidates,
    ).prepare();
    expect(result.status, NetworkPreparationStatus.ready);
    expect(result.message, '网络配置已准备好');
    expect(result.candidate, same(candidates.last));
    expect(result.bindAddress!.type, InternetAddressType.IPv4);
    expect(result.bindAddress!.address, '192.168.1.12');
    expect(
      result.selection!.status,
      WindowsNetworkSelectionStatus.singleInterface,
    );
    expect(result.error, isNull);
  });

  test('空查询表达为无可用网卡，不生成回环监听配置', () async {
    final result = await NetworkPreparation(queryCandidates: () async => [])
        .prepare();
    expect(result.status, NetworkPreparationStatus.unavailable);
    expect(result.message, '未找到可用网卡');
    expect(result.selection!.options, isEmpty);
    expect(result.candidate, isNull);
    expect(result.bindAddress, isNull);
    expect(result.error, isNull);
  });

  test('多网卡即使各自只有一个地址也保持网卡待选', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12']),
        local(18, ['192.168.2.18']),
      ],
      [adapter(12), adapter(18)],
    ).query();
    final result = await NetworkPreparation(
      queryCandidates: () async => candidates,
    ).prepare();
    expect(result.status, NetworkPreparationStatus.interfaceRequired);
    expect(result.message, '发现多张可用网卡，尚未确定共享网络');
    expect(result.selection!.options, hasLength(2));
    expect(result.candidate, isNull);
    expect(result.bindAddress, isNull);
  });

  test('单网卡的同级多地址表达为地址待选，不默认取第一条', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12', '192.168.1.13']),
      ],
      [adapter(12)],
    ).query();
    final result = await NetworkPreparation(
      queryCandidates: () async => candidates,
    ).prepare();
    expect(result.status, NetworkPreparationStatus.addressRequired);
    expect(result.message, '当前网卡有多个可用地址，尚未确定共享地址');
    expect(
      result.selection!.singleOption!.addressSelection.preferredCandidates,
      hasLength(2),
    );
    expect(result.candidate, isNull);
    expect(result.bindAddress, isNull);
  });

  test('重复链路本地 IPv6 去重后可准备，并使用当前接口作用域', () async {
    final candidates = await reader(
      [
        local(25, ['fe80::1%99', 'fe80:0:0:0:0:0:0:1%77']),
      ],
      [adapter(0, ipv6: 25)],
    ).query();
    final result = await NetworkPreparation(
      queryCandidates: () async => candidates,
    ).prepare();
    expect(result.status, NetworkPreparationStatus.ready);
    expect(result.bindAddress!.address, 'fe80::1%25');
    expect(result.candidate!.interfaceIndex, 25);
    expect(result.selection!.singleOption!.candidates, hasLength(2));
  });

  test('查询异常或错误表达为准备失败，保留原始原因及中文提示', () async {
    for (final error in [
      const SocketException('模拟系统查询异常'),
      StateError('模拟查询错误'),
    ]) {
      final result = await NetworkPreparation(
        queryCandidates: () async => throw error,
      ).prepare();
      expect(result.status, NetworkPreparationStatus.failed);
      expect(result.message, '无法准备局域网网络，请重试');
      expect(result.error, same(error));
      expect(result.selection, isNull);
      expect(result.candidate, isNull);
      expect(result.bindAddress, isNull);
    }
  });

  test('作用域转换失败时不会报告准备成功，仍保留查询快照供定位', () async {
    const invalidIndex = 0x100000000;
    final candidates = await reader(
      [
        local(invalidIndex, ['fe80::1']),
      ],
      [adapter(0, ipv6: invalidIndex)],
    ).query();
    final result = await NetworkPreparation(
      queryCandidates: () async => candidates,
    ).prepare();
    expect(result.status, NetworkPreparationStatus.failed);
    expect(result.selection!.options, hasLength(1));
    expect(result.error, isA<StateError>());
    expect(result.candidate, isNull);
    expect(result.bindAddress, isNull);
  });

  test('再次准备重新查询，不复用旧成功地址；失败后可恢复', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12']),
      ],
      [adapter(12)],
    ).query();
    var calls = 0;
    final preparation = NetworkPreparation(
      queryCandidates: () async {
        calls++;
        if (calls == 1 || calls == 4) return candidates;
        if (calls == 2) return [];
        throw StateError('模拟临时故障');
      },
    );
    final first = await preparation.prepare();
    expect(first.status, NetworkPreparationStatus.ready);
    expect(
      (await preparation.prepare()).status,
      NetworkPreparationStatus.unavailable,
    );
    final failed = await preparation.prepare();
    expect(failed.status, NetworkPreparationStatus.failed);
    expect(failed.bindAddress, isNull);
    expect(
      (await preparation.prepare()).status,
      NetworkPreparationStatus.ready,
    );
    expect(calls, 4);
    expect(first.bindAddress!.address, '192.168.1.12');
  });

  test('默认 Windows 查询可生成网络准备结果，只有就绪状态提供监听地址', () async {
    final result = await NetworkPreparation().prepare();
    expect(result.status, isNot(NetworkPreparationStatus.failed));
    if (result.status == NetworkPreparationStatus.ready) {
      expect(result.candidate, isNotNull);
      expect(result.bindAddress, isNotNull);
      expect(result.bindAddress!.isLoopback, false);
    } else {
      expect(result.candidate, isNull);
      expect(result.bindAddress, isNull);
    }
    expect(result.error, isNull);
  }, skip: !Platform.isWindows);
}
