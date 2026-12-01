import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';
import 'package:netpouch/platform/windows_peer_discovery.dart';
import 'package:netpouch/platform/windows_peer_service_publisher.dart';
import 'package:nsd/nsd.dart' as nsd;

const terminalId = '919108f7-52d1-4320-9bac-f847db4148a8';
const otherId = '550e8400-e29b-41d4-a716-446655440000';

class PublisherStub {
  final requests = <nsd.Service>[];
  final registrations = <nsd.Registration>[];
  final withdrawals = <nsd.Registration>[];
  bool failRegister = false;
  bool failUnregister = false;
  bool rename = false;
  Completer<void>? registering;

  late final publisher = WindowsPeerServicePublisher(
    registerService: (service) async {
      requests.add(service);
      await registering?.future;
      if (failRegister) {
        throw nsd.NsdError(nsd.ErrorCause.internalError, '模拟注册失败');
      }
      final actual = rename
          ? nsd.Service(
              name: '${service.name} (2)',
              type: service.type,
              port: service.port,
              txt: service.txt,
            )
          : service;
      final registration = nsd.Registration('注册-${requests.length}', actual);
      registrations.add(registration);
      return registration;
    },
    unregisterService: (registration) async {
      withdrawals.add(registration);
      if (failUnregister) {
        throw nsd.NsdError(nsd.ErrorCause.internalError, '模拟撤销失败');
      }
    },
  );
}

void main() {
  late PublisherStub stub;

  setUp(() {
    stub = PublisherStub();
    addTearDown(() async {
      stub.failUnregister = false;
      await stub.publisher.close();
    });
  });

  test('仅发布服务类型、稳定实例名、实际端口及完整终端 ID', () async {
    expect(stub.publisher.isPublished, false);
    await stub.publisher.publish(terminalId: terminalId, port: 9090);
    final request = stub.requests.single;
    expect(request.type, '_netpouch._tcp');
    expect(request.name, 'netpouch-$terminalId');
    expect(request.port, 9090);
    expect(request.txt!.keys, ['terminalId']);
    expect(utf8.decode(request.txt!['terminalId']!), terminalId);
    expect(request.host, isNull);
    expect(request.addresses, isNull);
    expect(stub.publisher.isPublished, true);
  });

  test('相同资料的并发及重复发布只产生一次原生注册', () async {
    await Future.wait([
      stub.publisher.publish(terminalId: terminalId, port: 8080),
      stub.publisher.publish(terminalId: terminalId, port: 8080),
    ]);
    await stub.publisher.publish(terminalId: terminalId, port: 8080);
    expect(stub.requests, hasLength(1));
  });

  test('改变端口或终端 ID 前必须先撤销，拒绝时保留旧注册', () async {
    await stub.publisher.publish(terminalId: terminalId, port: 8080);
    await expectLater(
      stub.publisher.publish(terminalId: terminalId, port: 9090),
      throwsStateError,
    );
    await expectLater(
      stub.publisher.publish(terminalId: otherId, port: 8080),
      throwsStateError,
    );
    expect(stub.requests, hasLength(1));
    expect(stub.withdrawals, isEmpty);
    expect(stub.publisher.isPublished, true);
  });

  test('发布前和重复撤销安全，撤销后可以发布新端口', () async {
    await stub.publisher.unpublish();
    await stub.publisher.publish(terminalId: terminalId, port: 8080);
    await Future.wait([stub.publisher.unpublish(), stub.publisher.unpublish()]);
    expect(stub.withdrawals, hasLength(1));
    expect(stub.publisher.isPublished, false);
    await stub.publisher.publish(terminalId: terminalId, port: 9090);
    expect(stub.requests.last.port, 9090);
    expect(stub.publisher.isPublished, true);
  });

  test('注册尚未完成时的撤销按顺序执行，不遗留迟到的注册', () async {
    stub.registering = Completer<void>();
    final publishing = stub.publisher.publish(
      terminalId: terminalId,
      port: 8080,
    );
    final withdrawing = stub.publisher.unpublish();
    await Future<void>.delayed(Duration.zero);
    expect(stub.publisher.isPublished, false);
    expect(stub.withdrawals, isEmpty);
    stub.registering!.complete();
    await Future.wait([publishing, withdrawing]);
    expect(stub.withdrawals.single, same(stub.registrations.single));
    expect(stub.publisher.isPublished, false);
  });

  test('注册过程中关闭会等待撤销完成，关闭后禁止再次发布', () async {
    stub.registering = Completer<void>();
    final publishing = stub.publisher.publish(
      terminalId: terminalId,
      port: 8080,
    );
    final closing = stub.publisher.close();
    await expectLater(
      stub.publisher.publish(terminalId: terminalId, port: 8080),
      throwsStateError,
    );
    stub.registering!.complete();
    await Future.wait([publishing, closing]);
    await stub.publisher.close();
    expect(stub.withdrawals, hasLength(1));
    expect(stub.publisher.isPublished, false);
  });

  test('原生注册失败提供中文异常，后续可以重试注册', () async {
    stub.failRegister = true;
    await expectLater(
      stub.publisher.publish(terminalId: terminalId, port: 8080),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          '异常说明',
          '无法发布 Windows 服务',
        ),
      ),
    );
    expect(stub.publisher.isPublished, false);
    expect(stub.withdrawals, isEmpty);
    stub.failRegister = false;
    await stub.publisher.publish(terminalId: terminalId, port: 8080);
    expect(stub.requests, hasLength(2));
    expect(stub.publisher.isPublished, true);
  });

  test('撤销失败保留实际句柄并阻止再次发布，平台恢复时可以再次清理', () async {
    await stub.publisher.publish(terminalId: terminalId, port: 8080);
    stub.failUnregister = true;
    await expectLater(
      stub.publisher.unpublish(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          '异常说明',
          '无法撤销 Windows 服务，原注册状态尚未确认',
        ),
      ),
    );
    expect(stub.publisher.isPublished, true);
    await expectLater(
      stub.publisher.publish(terminalId: terminalId, port: 8080),
      throwsStateError,
    );
    await expectLater(
      stub.publisher.publish(terminalId: terminalId, port: 9090),
      throwsStateError,
    );
    expect(stub.requests, hasLength(1));
    stub.failUnregister = false;
    await stub.publisher.unpublish();
    expect(
      stub.withdrawals.every(
        (value) => identical(value, stub.registrations.single),
      ),
      true,
    );
    expect(stub.publisher.isPublished, false);
  });

  test('关闭失败时保持禁止发布，重复关闭可再次请求清理', () async {
    await stub.publisher.publish(terminalId: terminalId, port: 8080);
    stub.failUnregister = true;
    await expectLater(stub.publisher.close(), throwsStateError);
    await expectLater(
      stub.publisher.publish(terminalId: terminalId, port: 8080),
      throwsStateError,
    );
    stub.failUnregister = false;
    await stub.publisher.close();
    await stub.publisher.close();
    expect(stub.withdrawals, hasLength(2));
    expect(stub.publisher.isPublished, false);
  });

  test('平台因冲突调整实例名后，撤销仍使用实际返回的注册', () async {
    stub.rename = true;
    await stub.publisher.publish(terminalId: terminalId, port: 8080);
    final actual = stub.registrations.single;
    expect(actual.service.name, 'netpouch-$terminalId (2)');
    await stub.publisher.publish(terminalId: terminalId, port: 8080);
    await stub.publisher.unpublish();
    expect(stub.requests, hasLength(1));
    expect(stub.withdrawals.single, same(actual));
    expect(utf8.decode(actual.service.txt!['terminalId']!), terminalId);
  });

  test('无效 ID 和端口在调用原生注册前被拒绝', () async {
    for (final id in ['', '无效 ID', terminalId.toUpperCase()]) {
      await expectLater(
        stub.publisher.publish(terminalId: id, port: 8080),
        throwsArgumentError,
      );
    }
    for (final port in [0, -1, 65536]) {
      await expectLater(
        stub.publisher.publish(terminalId: terminalId, port: port),
        throwsArgumentError,
      );
    }
    expect(stub.requests, isEmpty);
    await stub.publisher.publish(terminalId: terminalId, port: 65535);
    expect(stub.requests.single.port, 65535);
  });

  test('发布资料能被现有发现适配器识别，撤销记录后发出移除事件', () async {
    await stub.publisher.publish(terminalId: terminalId, port: 9090);
    final published = stub.registrations.single.service;
    final browser = nsd.Discovery('模拟浏览');
    final discovery = WindowsPeerDiscovery(
      startDiscovery: (
        type, {
        autoResolve = true,
        ipLookupType = nsd.IpLookupType.none,
      }) async => browser,
      stopDiscovery: (_) async {},
      resolveService: (_) async => nsd.Service(
        name: published.name,
        type: published.type,
        port: published.port,
        txt: published.txt,
        addresses: [InternetAddress('192.168.1.12')],
      ),
    );
    addTearDown(discovery.close);
    final events = <PeerDiscoveryEvent>[];
    final subscription = discovery.events.listen(events.add);
    addTearDown(subscription.cancel);
    await discovery.start();
    browser.add(published);
    await Future<void>.delayed(Duration.zero);
    final found = events.single as PeerDiscovered;
    expect(found.advertisedTerminalId, terminalId);
    expect(found.addresses.single.port, 9090);
    await stub.publisher.unpublish();
    browser.remove(published);
    await Future<void>.delayed(Duration.zero);
    expect(events.last, isA<PeerServiceRemoved>());
    expect(events.last.serviceKey, found.serviceKey);
  });
}
