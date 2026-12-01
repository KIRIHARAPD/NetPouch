import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';
import 'package:netpouch/platform/windows_peer_discovery.dart';
import 'package:nsd/nsd.dart' as nsd;

const terminalId = '919108f7-52d1-4320-9bac-f847db4148a8';

nsd.Service service({
  String name = '书房',
  String id = terminalId,
  int port = 8080,
}) => nsd.Service(
  name: name,
  type: WindowsPeerDiscovery.serviceType,
  port: port,
  txt: {'terminalId': Uint8List.fromList(utf8.encode(id))},
  addresses: [InternetAddress('192.168.1.12'), InternetAddress('::1')],
);

Future<void> settle() => Future<void>.delayed(Duration.zero);

class BrowserStub {
  int starts = 0;
  int stops = 0;
  bool failStart = false;
  bool failStop = false;
  final browsers = <nsd.Discovery>[];
  Future<nsd.Service> Function(nsd.Service)? resolve;
  Future<List<InternetAddress>> Function(String)? lookup;
  Completer<void>? starting;
  nsd.Service? initialService;

  nsd.Discovery get browser => browsers.last;

  late final adapter = WindowsPeerDiscovery(
    startDiscovery:
        (
          type, {
          autoResolve = true,
          ipLookupType = nsd.IpLookupType.none,
        }) async {
          starts++;
          expect(type, WindowsPeerDiscovery.serviceType);
          expect(autoResolve, false);
          expect(ipLookupType, nsd.IpLookupType.none);
          await starting?.future;
          if (failStart) throw StateError('模拟原生启动失败');
          final result = nsd.Discovery('浏览-$starts');
          if (initialService != null) result.add(initialService!);
          browsers.add(result);
          return result;
        },
    stopDiscovery: (discovery) async {
      stops++;
      expect(discovery, browser);
      if (failStop) throw StateError('模拟原生停止失败');
    },
    resolveService: (value) async =>
        resolve == null ? value : await resolve!(value),
    lookupAddresses: (host) async {
      if (lookup == null) throw StateError('测试未配置主机名查询');
      return lookup!(host);
    },
  );
}

void main() {
  late BrowserStub stub;
  late List<PeerDiscoveryEvent> events;
  late List<Object> errors;

  setUp(() {
    stub = BrowserStub();
    events = [];
    errors = [];
    final subscription = stub.adapter.events.listen(
      events.add,
      onError: errors.add,
    );
    addTearDown(() async {
      stub.failStop = false;
      await stub.adapter.close();
      await subscription.cancel();
    });
  });

  test('补读启动前已有记录，并转换终端 ID、端口和多个地址', () async {
    stub.initialService = service(port: 9090);
    await stub.adapter.start();
    await settle();
    final found = events.single as PeerDiscovered;
    expect(found.advertisedTerminalId, terminalId);
    expect(found.addresses.map((address) => address.host), [
      '192.168.1.12',
      '::1',
    ]);
    expect(found.addresses.map((address) => address.port), [9090, 9090]);
    expect(errors, isEmpty);
  });

  test('Windows 仅返回主机名时，继续解析局域网主机地址', () async {
    stub.resolve = (_) async =>
        nsd.Service(host: 'study.local.', port: 9090, txt: service().txt);
    stub.lookup = (host) async {
      expect(host, 'study.local');
      return [InternetAddress('192.168.1.38')];
    };
    await stub.adapter.start();
    stub.browser.add(service());
    await settle();
    final event = events.single as PeerDiscovered;
    expect(event.addresses.single.host, '192.168.1.38');
    expect(event.addresses.single.port, 9090);
  });

  test('不查询公网主机名，且忽略停止后才完成的主机名查询结果', () async {
    final lookup = Completer<List<InternetAddress>>();
    stub.lookup = (_) => lookup.future;
    stub.resolve = (_) async =>
        nsd.Service(host: 'example.com', port: 8080, txt: service().txt);
    await stub.adapter.start();
    stub.browser.add(service(name: '公网记录'));
    await settle();
    expect(events.single, isA<PeerServiceResolutionFailed>());
    expect(errors, isEmpty);
    stub.resolve = (_) async =>
        nsd.Service(host: 'study.local', port: 8080, txt: service().txt);
    stub.browser.add(service());
    await settle();
    await stub.adapter.stop();
    lookup.complete([InternetAddress('192.168.1.38')]);
    await settle();
    expect(events, hasLength(1));
    expect(errors, isEmpty);
  });

  test('服务消失时使用原记录键，重新出现时接受新端口', () async {
    await stub.adapter.start();
    stub.browser.add(service());
    await settle();
    final key = events.single.serviceKey;
    stub.browser.remove(service());
    stub.browser.add(service(port: 9090));
    await settle();
    expect(events[1], isA<PeerServiceRemoved>());
    expect(events.map((event) => event.serviceKey), [key, key, key]);
    expect((events.last as PeerDiscovered).addresses.first.port, 9090);
  });

  test('相同终端 ID 的不同服务记录分别移除', () async {
    await stub.adapter.start();
    stub.browser.add(service(name: '有线'));
    stub.browser.add(service(name: '无线'));
    await settle();
    stub.browser.remove(service(name: '无线'));
    await settle();
    expect(events[0].serviceKey, isNot(events[1].serviceKey));
    expect(events.last.serviceKey, events[1].serviceKey);
    expect(events.last, isA<PeerServiceRemoved>());
  });

  test('缺少 ID、错误编码、无效 ID、端口或空地址均不生成发现事件', () async {
    await stub.adapter.start();
    final invalid = [
      const nsd.Service(),
      nsd.Service(
        txt: {
          'terminalId': Uint8List.fromList([0xff]),
        },
        port: 8080,
      ),
      service(id: '无效 ID'),
      service(port: 0),
      nsd.Service(txt: service().txt, port: 8080, addresses: []),
    ];
    for (var i = 0; i < invalid.length; i++) {
      stub.resolve = (_) async => invalid[i];
      stub.browser.add(service(name: '错误记录-$i'));
      await settle();
    }
    expect(events, hasLength(invalid.length));
    expect(errors, isEmpty);
    expect(
      events.every(
        (event) =>
            event is PeerServiceResolutionFailed &&
            event.error.toString().contains('无法解析 NetPouch 服务记录'),
      ),
      true,
    );
  });

  test('忽略其他类型服务和空名称', () async {
    await stub.adapter.start();
    stub.browser.add(const nsd.Service(name: '打印机', type: '_ipp._tcp'));
    stub.browser.add(
      const nsd.Service(name: ' ', type: WindowsPeerDiscovery.serviceType),
    );
    await settle();
    expect(events, isEmpty);
    expect(errors, isEmpty);
  });

  test('解析失败按记录报告中文错误，不阻止后续发现', () async {
    await stub.adapter.start();
    stub.resolve = (_) async => throw StateError('模拟解析失败');
    stub.browser.add(service(name: '失败记录'));
    await settle();
    stub.resolve = null;
    stub.browser.add(service(name: '正常记录'));
    await settle();
    expect(errors, isEmpty);
    expect(events.first, isA<PeerServiceResolutionFailed>());
    expect(events.last, isA<PeerDiscovered>());
  });

  test('解析失败记录消失时仍通知移除，以清理记录诊断', () async {
    await stub.adapter.start();
    stub.resolve = (_) async => throw StateError('模拟解析失败');
    stub.browser.add(service(name: '失败记录'));
    await settle();
    final key = events.single.serviceKey;
    stub.browser.remove(service(name: '失败记录'));
    await settle();
    expect(events.last, isA<PeerServiceRemoved>());
    expect(events.last.serviceKey, key);
  });

  test('服务已移除时，迟到的解析结果不能重新加入记录', () async {
    final resolving = Completer<nsd.Service>();
    stub.resolve = (_) => resolving.future;
    await stub.adapter.start();
    stub.browser.add(service());
    stub.browser.remove(service());
    resolving.complete(service());
    await settle();
    expect(events, isEmpty);
    expect(errors, isEmpty);
  });

  test('停止及重新启动后，旧浏览的解析结果不能污染新一轮发现', () async {
    final resolving = Completer<nsd.Service>();
    stub.resolve = (_) => resolving.future;
    await stub.adapter.start();
    stub.browser.add(service());
    await stub.adapter.stop();
    stub.resolve = null;
    await stub.adapter.start();
    stub.browser.add(service(port: 9090));
    resolving.complete(service());
    await settle();
    expect(events, hasLength(1));
    expect((events.single as PeerDiscovered).addresses.first.port, 9090);
  });

  test('并发启动复用浏览，重复停止安全，停止后可以重启', () async {
    await stub.adapter.stop();
    await Future.wait([stub.adapter.start(), stub.adapter.start()]);
    expect(stub.starts, 1);
    await Future.wait([stub.adapter.stop(), stub.adapter.stop()]);
    expect(stub.stops, 1);
    await stub.adapter.start();
    expect(stub.starts, 2);
  });

  test('启动过程中的关闭按顺序释放资源，关闭后禁止重新启动', () async {
    stub.starting = Completer<void>();
    final starting = stub.adapter.start();
    final closing = stub.adapter.close();
    stub.starting!.complete();
    await Future.wait([starting, closing]);
    await stub.adapter.close();
    expect(stub.stops, 1);
    await expectLater(stub.adapter.start(), throwsStateError);
  });

  test('启动失败报告中文异常，之后仍可重试', () async {
    stub.failStart = true;
    await expectLater(
      stub.adapter.start(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          '异常说明',
          '无法启动 Windows 设备发现',
        ),
      ),
    );
    stub.failStart = false;
    await stub.adapter.start();
    expect(stub.starts, 2);
  });

  test('停止失败保留资源句柄以便重试，并禁止启动第二次浏览', () async {
    await stub.adapter.start();
    stub.failStop = true;
    await expectLater(stub.adapter.stop(), throwsStateError);
    await expectLater(stub.adapter.start(), throwsStateError);
    expect(stub.starts, 1);
    stub.failStop = false;
    await stub.adapter.stop();
    await stub.adapter.start();
    expect(stub.starts, 2);
  });

  test('关闭失败后允许再次关闭，且始终不再接受启动', () async {
    await stub.adapter.start();
    stub.failStop = true;
    await expectLater(stub.adapter.close(), throwsStateError);
    await expectLater(stub.adapter.start(), throwsStateError);
    stub.failStop = false;
    await stub.adapter.close();
    expect(stub.stops, 2);
  });

  test('暂停的事件订阅不会阻塞关闭原生浏览资源', () async {
    final paused = stub.adapter.events.listen((_) {})..pause();
    await stub.adapter.start();
    await stub.adapter.close().timeout(const Duration(seconds: 1));
    expect(stub.stops, 1);
    await paused.cancel();
  });
}
