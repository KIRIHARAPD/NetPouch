import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/platform/windows_network_candidates.dart';
import 'package:netpouch/platform/windows_network_adapter_info.dart';
import 'package:netpouch/platform/windows_network_selection.dart';

import 'windows_network_candidates_test.dart' show local, adapter, reader;

void main() {
  test('普通 IPv4 优先于普通 IPv6 及链路本地地址，输入顺序不影响选择', () async {
    final candidates = await reader(
      [
        local(12, ['fe80::1', '169.254.1.12', 'fd12::12', '192.168.1.12']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    for (final input in [candidates, candidates.reversed]) {
      final option = WindowsNetworkSelection.fromCandidates(input)
          .singleOption!;
      final result = option.addressSelection;
      expect(result.status, WindowsAddressSelectionStatus.singleAddress);
      expect(result.singleCandidate!.address.address, '192.168.1.12');
    }
  });

  test('缺少普通 IPv4 时，普通 IPv6 优先于链路本地 IPv4', () async {
    final candidates = await reader(
      [
        local(12, ['169.254.1.12', 'fe80::1', '2001:db8::12']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    final result = WindowsNetworkSelection.fromCandidates(candidates)
        .singleOption!
        .addressSelection;
    expect(result.singleCandidate!.address.address, '2001:db8::12');
    expect(result.status, WindowsAddressSelectionStatus.singleAddress);
  });

  test('IPv6 链路本地完整前缀范围使用相同作用域及低优先级规则', () async {
    for (final host in ['fe80::1', 'fe90::1', 'fea0::1', 'febf::1']) {
      final candidates = await reader(
        [
          local(12, [host, 'fd12::1']),
        ],
        [adapter(12, ipv6: 12)],
      ).query();
      expect(candidates.first.requiresScope, true, reason: host);
      final result = WindowsNetworkSelection.fromCandidates(candidates)
          .singleOption!
          .addressSelection;
      expect(result.singleCandidate!.address.address, 'fd12::1', reason: host);
    }
    final outside = await reader(
      [
        local(12, ['fe7f::1', 'fec0::1']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    expect(outside.every((candidate) => !candidate.requiresScope), true);
  });

  test('只有链路本地地址时优先 IPv4，仍保留 IPv6 原候选', () async {
    final candidates = await reader(
      [
        local(12, ['fe80::1', '169.254.1.12']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    final option = WindowsNetworkSelection.fromCandidates(candidates)
        .singleOption!;
    expect(
      option.addressSelection.singleCandidate!.address.type,
      InternetAddressType.IPv4,
    );
    expect(option.candidates, hasLength(2));
  });

  test('只有一个链路本地 IPv6 时保留其作用域转换能力', () async {
    final candidates = await reader(
      [
        local(25, ['fe80::1']),
      ],
      [adapter(0, ipv6: 25)],
    ).query();
    final result = WindowsNetworkSelection.fromCandidates(candidates)
        .singleOption!
        .addressSelection;
    expect(result.singleCandidate!.bindAddress.address, 'fe80::1%25');
    expect(result.singleCandidate!.requiresScope, true);
  });

  test('最高优先级有多个地址时保持待选，不转而选择低优先级唯一地址', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12', 'fd12::12', '192.168.1.13', '192.168.1.12']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    for (final input in [candidates, candidates.reversed]) {
      final result = WindowsNetworkSelection.fromCandidates(input)
          .singleOption!
          .addressSelection;
      expect(result.status, WindowsAddressSelectionStatus.requiresSelection);
      expect(result.singleCandidate, isNull);
      expect(
        result.preferredCandidates
            .map((candidate) => candidate.address.address)
            .toSet(),
        {'192.168.1.12', '192.168.1.13'},
      );
    }
  });

  test('同网卡的 IPv6 文本写法及旧作用域不同但字节相同，只保留一个选项', () async {
    final candidates = await reader(
      [
        local(12, ['fe80::1%99', 'fe80:0:0:0:0:0:0:1%77']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    final result = WindowsNetworkSelection.fromCandidates(candidates)
        .singleOption!
        .addressSelection;
    expect(result.preferredCandidates, hasLength(1));
    expect(result.status, WindowsAddressSelectionStatus.singleAddress);
    expect(result.singleCandidate!.bindAddress.address, 'fe80::1%12');
  });

  test('地址偏好不改变多网卡待选状态，相同地址保留各网卡关联', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12', 'fd12::12']),
        local(18, ['192.168.1.12']),
      ],
      [adapter(12, ipv6: 12), adapter(18)],
    ).query();
    final selection = WindowsNetworkSelection.fromCandidates(candidates);
    expect(selection.status, WindowsNetworkSelectionStatus.requiresSelection);
    expect(selection.singleOption, isNull);
    expect(
      selection.options.map(
        (option) => option.addressSelection.singleCandidate!.interfaceIndex,
      ),
      [12, 18],
    );
  });

  test('优先地址列表不可修改，计算结果不移除或修改原网卡候选', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12', '192.168.1.12', 'fd12::12']),
      ],
      [adapter(12, ipv6: 12)],
    ).query();
    final option = WindowsNetworkSelection.fromCandidates(candidates)
        .singleOption!;
    final result = option.addressSelection;
    expect(result.preferredCandidates, hasLength(1));
    expect(() => result.preferredCandidates.clear(), throwsUnsupportedError);
    expect(option.candidates, candidates);
    expect(option.candidates, hasLength(3));
    expect(
      option.addressSelection.singleCandidate,
      same(result.singleCandidate),
    );
  });

  test('没有地址候选时表达为无可用网卡，不提供唯一选项', () {
    final result = WindowsNetworkSelection.fromCandidates([]);
    expect(result.status, WindowsNetworkSelectionStatus.unavailable);
    expect(result.options, isEmpty);
    expect(result.singleOption, isNull);
  });

  test('同一网卡的多个双栈地址合为一个选项并保留原候选', () async {
    final candidates = await reader(
      [
        local(18, ['192.168.1.12', 'fd12::12', 'fe80::12']),
      ],
      [adapter(12, ipv6: 18)],
    ).query();
    final result = WindowsNetworkSelection.fromCandidates(candidates);
    expect(result.status, WindowsNetworkSelectionStatus.singleInterface);
    expect(result.options, hasLength(1));
    expect(result.singleOption, same(result.options.single));
    expect(result.singleOption!.candidates, candidates);
    expect(result.singleOption!.candidates.last, same(candidates.last));
    expect(result.singleOption!.candidates.last.requiresScope, true);
    expect(
      result.singleOption!.candidates.map(
        (candidate) => candidate.interfaceIndex,
      ),
      [12, 18, 18],
    );
  });

  test('多张网卡必须待选择，列表先后顺序不会使第一张被自动选定', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12']),
        local(18, ['192.168.2.18']),
      ],
      [adapter(12), adapter(18, type: 71)],
    ).query();
    for (final input in [candidates, candidates.reversed]) {
      final result = WindowsNetworkSelection.fromCandidates(input);
      expect(result.status, WindowsNetworkSelectionStatus.requiresSelection);
      expect(result.options, hasLength(2));
      expect(result.singleOption, isNull);
    }
  });

  test('相同 IP 出现在不同网卡上时不合并，链路本地地址保留各自作用域', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12', 'fe80::1']),
        local(18, ['192.168.1.12', 'fe80::1']),
      ],
      [adapter(12, ipv6: 12), adapter(18, ipv6: 18)],
    ).query();
    final result = WindowsNetworkSelection.fromCandidates(candidates);
    expect(result.options, hasLength(2));
    expect(result.options.map((option) => option.candidates.length), [2, 2]);
    expect(
      result.options.map((option) => option.candidates.last.interfaceIndex),
      [12, 18],
    );
    expect(result.singleOption, isNull);
  });

  test('跨快照中相同显示名和索引不代替系统网卡标识', () async {
    final first = await reader(
      [
        local(12, ['192.168.1.12']),
      ],
      [adapter(12, ipv6: 0, name: '同名')],
    ).query();
    final other = await reader(
      [
        local(12, ['192.168.1.13']),
      ],
      [
        const WindowsNetworkAdapterInfo(
          adapterName: '另一张网卡',
          friendlyName: '同名',
          ipv4Index: 12,
          ipv6Index: 0,
          interfaceTypeValue: 6,
          operStatusValue: 1,
        ),
      ],
    ).query();
    final result = WindowsNetworkSelection.fromCandidates([...first, ...other]);
    expect(result.options, hasLength(2));
    expect(result.status, WindowsNetworkSelectionStatus.requiresSelection);
  });

  test('输入列表改变不影响结果，选项与地址列表均不能从外部修改', () async {
    final candidates = await reader(
      [
        local(12, ['192.168.1.12']),
      ],
      [adapter(12)],
    ).query();
    final input = [...candidates];
    final result = WindowsNetworkSelection.fromCandidates(input);
    input.clear();
    expect(result.singleOption!.candidates.single, same(candidates.single));
    expect(() => result.options.clear(), throwsUnsupportedError);
    expect(
      () => result.singleOption!.candidates.clear(),
      throwsUnsupportedError,
    );
  });

  test('每次按新查询结果整理，不保留旧网卡或旧地址', () async {
    final first = WindowsNetworkSelection.fromCandidates(
      await reader(
        [
          local(12, ['192.168.1.12']),
          local(18, ['192.168.2.18']),
        ],
        [adapter(12), adapter(18)],
      ).query(),
    );
    final next = WindowsNetworkSelection.fromCandidates(
      await reader(
        [
          local(12, ['192.168.1.38']),
        ],
        [adapter(12)],
      ).query(),
    );
    expect(first.status, WindowsNetworkSelectionStatus.requiresSelection);
    expect(next.status, WindowsNetworkSelectionStatus.singleInterface);
    expect(
      next.singleOption!.candidates.single.address.address,
      '192.168.1.38',
    );
    expect(
      first.options.first.candidates.single.address.address,
      '192.168.1.12',
    );
  });

  test('真实 Windows 查询结果可整理为与网卡分组数量一致的状态', () async {
    final candidates = await WindowsNetworkCandidates().query();
    final result = WindowsNetworkSelection.fromCandidates(candidates);
    expect(
      result.options.expand((option) => option.candidates).length,
      candidates.length,
    );
    if (result.options.isEmpty) {
      expect(result.status, WindowsNetworkSelectionStatus.unavailable);
    } else if (result.options.length == 1) {
      expect(result.status, WindowsNetworkSelectionStatus.singleInterface);
    } else {
      expect(result.status, WindowsNetworkSelectionStatus.requiresSelection);
      expect(result.singleOption, isNull);
    }
  }, skip: !Platform.isWindows);
}
