import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/platform/local_network_interfaces.dart';

class TestAddress implements InterfaceAddress {
  TestAddress(
    String value, {
    this.prefixLength = 24,
    this.broadcast,
    InternetAddressType? type,
  }) : _address = InternetAddress(value, type: type);

  final InternetAddress _address;
  @override
  final int prefixLength;
  @override
  final InternetAddress? broadcast;
  @override
  String get address => _address.address;
  @override
  String get host => _address.host;
  @override
  InternetAddressType get type => _address.type;
  @override
  Uint8List get rawAddress => _address.rawAddress;
  @override
  bool get isLoopback => _address.isLoopback;
  @override
  bool get isLinkLocal => _address.isLinkLocal;
  @override
  bool get isMulticast => _address.isMulticast;
  @override
  Future<InternetAddress> reverse() => throw StateError('网卡查询不应执行反向 DNS 查询');
}

class TestInterface implements NetworkInterface {
  TestInterface(this.name, this.index, this.addresses);
  @override
  final String name;
  @override
  final int index;
  @override
  final List<InterfaceAddress> addresses;
}

LocalNetworkInterfaces source(List<NetworkInterface> interfaces) =>
    LocalNetworkInterfaces(
      query:
          ({
            includeLoopback = false,
            includeLinkLocal = false,
            type = InternetAddressType.any,
          }) async {
            expect(includeLoopback, false);
            expect(includeLinkLocal, true);
            expect(type, InternetAddressType.any);
            return interfaces;
          },
    );

void main() {
  test('保留网卡名称、索引、双栈地址及系统前缀信息', () async {
    final ipv4 = TestAddress(
      '192.168.1.12',
      broadcast: InternetAddress('192.168.1.255'),
    );
    final ipv6 = TestAddress('fd12::12', prefixLength: 64);
    final result = await source([
      TestInterface('以太网', 12, [ipv4, ipv6]),
    ]).query();
    expect(result.single.name, '以太网');
    expect(result.single.index, 12);
    expect(result.single.addresses, [ipv4, ipv6]);
    expect(result.single.addresses.first, same(ipv4));
    expect(result.single.addresses.first.broadcast!.address, '192.168.1.255');
    expect(result.single.addresses.last.prefixLength, 64);
  });

  test('排除回环、未指定、组播、全 255 广播及非 IP 地址', () async {
    final invalid = [
      '127.0.0.1',
      '127.0.0.2',
      '::1',
      '0.0.0.0',
      '::',
      '224.0.0.251',
      '239.255.255.250',
      'ff02::fb',
      '255.255.255.255',
    ];
    final valid = TestAddress('192.168.1.12');
    final result = await source([
      TestInterface('测试网卡', 4, [
        for (final address in invalid) TestAddress(address),
        TestAddress('本机套接字', type: InternetAddressType.unix),
        valid,
      ]),
    ]).query();
    expect(result.single.addresses, [valid]);
  });

  test('无地址或仅包含无效地址的网卡不进入候选列表', () async {
    final result = await source([
      TestInterface('空网卡', 1, []),
      TestInterface('回环网卡', 2, [TestAddress('::1')]),
      TestInterface('无线网络', 3, [TestAddress('192.168.1.20')]),
    ]).query();
    expect(result.map((interface) => interface.name), ['无线网络']);
  });

  test('返回快照与输入列表隔离，外部不能修改网卡或地址列表', () async {
    final addresses = <InterfaceAddress>[TestAddress('192.168.1.12')];
    final interfaces = <NetworkInterface>[TestInterface('以太网', 12, addresses)];
    final result = await source(interfaces).query();
    addresses.clear();
    interfaces.clear();
    expect(result.single.addresses.single.address, '192.168.1.12');
    expect(() => result.clear(), throwsUnsupportedError);
    expect(() => result.single.addresses.clear(), throwsUnsupportedError);
  });

  test('不同网卡上的相同链路本地 IPv6 地址保留各自接口关联', () async {
    final result = await source([
      TestInterface('有线', 4, [TestAddress('fe80::1234', prefixLength: 64)]),
      TestInterface('无线', 7, [TestAddress('fe80::1234', prefixLength: 64)]),
    ]).query();
    expect(result.map((interface) => interface.index), [4, 7]);
    expect(
      result.every((interface) => interface.addresses.single.isLinkLocal),
      true,
    );
    expect(result.map((interface) => interface.addresses.single.address), [
      'fe80::1234',
      'fe80::1234',
    ]);
  });

  test('候选查询保留虚拟网卡、全局及链路本地地址，不自行判定家庭局域网', () async {
    final result = await source([
      TestInterface('虚拟适配器', 10, [TestAddress('10.0.0.2')]),
      TestInterface('其他网卡', 11, [
        TestAddress('2001:db8::12', prefixLength: 64),
        TestAddress('169.254.1.2', prefixLength: 16),
      ]),
    ]).query();
    expect(result.map((interface) => interface.name), ['虚拟适配器', '其他网卡']);
    expect(result.last.addresses, hasLength(2));
  });

  test('无候选时返回空列表，再次调用会重新查询网络配置', () async {
    var queries = 0;
    final reader = LocalNetworkInterfaces(
      query:
          ({
            includeLoopback = false,
            includeLinkLocal = false,
            type = InternetAddressType.any,
          }) async {
            queries++;
            return queries == 1
                ? []
                : [
                    TestInterface('新网卡', 5, [TestAddress('192.168.1.15')]),
                  ];
          },
    );
    expect(await reader.query(), isEmpty);
    expect((await reader.query()).single.index, 5);
    expect(queries, 2);
  });

  test('系统查询失败报告中文异常并保留原因，后续允许重试', () async {
    const failure = SocketException('模拟系统查询失败');
    var fail = true;
    final reader = LocalNetworkInterfaces(
      query:
          ({
            includeLoopback = false,
            includeLinkLocal = false,
            type = InternetAddressType.any,
          }) async {
            if (fail) throw failure;
            return [];
          },
    );
    await expectLater(
      reader.query(),
      throwsA(
        isA<LocalNetworkInterfacesException>()
            .having((error) => error.cause, '原始异常', same(failure))
            .having((error) => error.toString(), '中文说明', '无法读取本机网卡地址，请重试'),
      ),
    );
    fail = false;
    expect(await reader.query(), isEmpty);
  });

  test('真实系统查询能返回候选快照，无可用网卡时允许为空', () async {
    final result = await LocalNetworkInterfaces().query();
    for (final interface in result) {
      expect(interface.addresses, isNotEmpty);
      for (final address in interface.addresses) {
        expect(
          address.type,
          anyOf(InternetAddressType.IPv4, InternetAddressType.IPv6),
        );
        expect(address.isLoopback, false);
        expect(address.isMulticast, false);
        expect(address.rawAddress.any((byte) => byte != 0), true);
      }
    }
  });
}
