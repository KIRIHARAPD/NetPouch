import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/app_runtime.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';
import 'package:netpouch/core/ports/peer_discovery.dart';
import 'package:netpouch/core/ports/peer_service_publisher.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';

const sampleId = '919108f7-52d1-4320-9bac-f847db4148a8';

Future<Map<String, dynamic>> readMetadata(AppRuntime runtime) async {
  return readMetadataAt(runtime.address!);
}

Future<Map<String, dynamic>> readMetadataAt(PeerAddress address) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final request = await client.getUrl(
      Uri(
        scheme: 'http',
        host: address.host,
        port: address.port,
        path: '/v1/terminal',
      ),
    );
    final response = await request.close();
    expect(response.statusCode, HttpStatus.ok);
    return jsonDecode(await response.transform(utf8.decoder).join())
        as Map<String, dynamic>;
  } finally {
    client.close(force: true);
  }
}

class FakePublisher implements PeerServicePublisher {
  @override
  bool isPublished = false;
  int publishes = 0;
  int unpublishes = 0;
  int closes = 0;
  String? terminalId;
  int? port;
  bool failPublish = false;
  bool failUnpublish = false;
  bool failClose = false;
  Future<void> Function()? onPublish;
  Future<void> Function()? onClose;

  @override
  Future<void> publish({required String terminalId, required int port}) async {
    publishes++;
    this.terminalId = terminalId;
    this.port = port;
    await onPublish?.call();
    // 模拟发布操作失败前已经留下部分注册状态。
    isPublished = true;
    if (failPublish) throw StateError('模拟服务发布失败');
  }

  @override
  Future<void> unpublish() async {
    unpublishes++;
    if (failUnpublish) throw StateError('模拟撤销发布失败');
    isPublished = false;
  }

  @override
  Future<void> close() async {
    closes++;
    await onClose?.call();
    if (failClose) throw StateError('模拟关闭发布器失败');
    isPublished = false;
  }
}

class FakeDiscovery implements PeerDiscovery {
  final _events = StreamController<PeerDiscoveryEvent>.broadcast();
  int starts = 0;
  int stops = 0;
  int closes = 0;
  bool isBrowsing = false;
  bool failStart = false;
  bool failStop = false;
  bool failClose = false;
  Future<void> Function()? onStart;
  Future<void> Function()? onStop;
  Future<void> Function()? onClose;

  @override
  Stream<PeerDiscoveryEvent> get events => _events.stream;
  bool get hasListener => _events.hasListener;
  void emit(PeerDiscoveryEvent event) => _events.add(event);
  void emitError(Object error) => _events.addError(error, StackTrace.current);
  Future<void> finishEvents() => _events.close();

  @override
  Future<void> start() async {
    starts++;
    await onStart?.call();
    isBrowsing = true;
    if (failStart) throw StateError('模拟设备浏览启动失败');
  }

  @override
  Future<void> stop() async {
    stops++;
    await onStop?.call();
    if (failStop) throw StateError('模拟设备浏览停止失败');
    isBrowsing = false;
  }

  @override
  Future<void> close() async {
    closes++;
    await onClose?.call();
    if (failClose) throw StateError('模拟设备发现器关闭失败');
    isBrowsing = false;
    await _events.close();
  }
}

void main() {
  late TerminalIdentityRepository terminal;
  late AppRuntime runtime;
  setUp(() {
    terminal = TerminalIdentityRepository(
      identity: const TerminalIdentity(terminalId: sampleId, name: '书房电脑'),
    );
    runtime = AppRuntime(
      terminalRepository: terminal,
      platform: PeerPlatform.windows,
    );
  });
  tearDown(() async {
    await runtime.close();
    await terminal.close();
  });

  AppRuntime publishedRuntime(FakePublisher publisher, {int port = 0}) {
    final configured = AppRuntime(
      terminalRepository: terminal,
      platform: PeerPlatform.windows,
      port: port,
      publisher: publisher,
    );
    addTearDown(() async {
      publisher.failClose = false;
      await configured.close();
    });
    return configured;
  }

  AppRuntime discoveredRuntime(
    FakeDiscovery discovery, {
    FakePublisher? publisher,
    int port = 0,
  }) {
    final configured = AppRuntime(
      terminalRepository: terminal,
      platform: PeerPlatform.windows,
      port: port,
      publisher: publisher,
      discovery: discovery,
    );
    addTearDown(() async {
      discovery.failClose = false;
      if (publisher != null) publisher.failClose = false;
      await configured.close();
    });
    return configured;
  }

  test('HTTP 与发布成功后才启动浏览，浏览启动完成后运行时才就绪', () async {
    final publisher = FakePublisher();
    final discovery = FakeDiscovery();
    final configured = discoveredRuntime(discovery, publisher: publisher);
    discovery.onStart = () async {
      expect(publisher.isPublished, true);
      expect(configured.isRunning, false);
      expect(configured.address, isNull);
      expect(
        (await readMetadataAt(
          PeerAddress(host: '127.0.0.1', port: publisher.port!),
        ))['terminalId'],
        sampleId,
      );
    };
    await configured.start();
    expect(discovery.isBrowsing, true);
    expect(configured.isRunning, true);
  });

  test('并发启动只浏览一次，关闭依次清理浏览、发布与 HTTP', () async {
    final order = <String>[];
    final publisher = FakePublisher();
    final discovery = FakeDiscovery();
    final configured = discoveredRuntime(discovery, publisher: publisher);
    final addresses = await Future.wait([
      configured.start(),
      configured.start(),
    ]);
    expect(discovery.starts, 1);
    expect(publisher.publishes, 1);
    discovery.onClose = () async {
      order.add('关闭浏览');
      expect(publisher.isPublished, true);
      expect((await readMetadataAt(addresses.first))['terminalId'], sampleId);
    };
    publisher.onClose = () async {
      order.add('撤销发布');
      expect(discovery.isBrowsing, false);
      expect((await readMetadataAt(addresses.first))['terminalId'], sampleId);
    };
    await Future.wait([configured.close(), configured.close()]);
    expect(order, ['关闭浏览', '撤销发布']);
    expect(discovery.closes, 1);
    expect(publisher.closes, 1);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      addresses.first.port,
    );
    await replacement.close();
  });

  test('浏览启动失败时停止残留浏览、撤销发布并停止 HTTP，之后可重试', () async {
    final publisher = FakePublisher();
    final discovery = FakeDiscovery()..failStart = true;
    final configured = discoveredRuntime(discovery, publisher: publisher);
    discovery.onStop = () async => expect(publisher.isPublished, true);
    await expectLater(
      configured.start(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          '异常说明',
          '模拟设备浏览启动失败',
        ),
      ),
    );
    expect(discovery.stops, 1);
    expect(discovery.isBrowsing, false);
    expect(publisher.unpublishes, 1);
    expect(publisher.isPublished, false);
    expect(configured.address, isNull);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      publisher.port!,
    );
    await replacement.close();
    discovery.failStart = false;
    await configured.start();
    expect(discovery.starts, 2);
    expect(publisher.publishes, 2);
    expect(configured.isRunning, true);
  });

  test('浏览停止失败也会撤销发布并释放监听，再启动前必须先清理旧浏览', () async {
    final publisher = FakePublisher();
    final discovery = FakeDiscovery()
      ..failStart = true
      ..failStop = true;
    final configured = discoveredRuntime(discovery, publisher: publisher);
    await expectLater(configured.start(), throwsStateError);
    expect(publisher.isPublished, false);
    expect(publisher.unpublishes, 1);
    expect(configured.address, isNull);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      publisher.port!,
    );
    await replacement.close();
    await expectLater(configured.start(), throwsStateError);
    expect(publisher.publishes, 1);
    expect(discovery.starts, 1);
    discovery.failStart = false;
    discovery.failStop = false;
    await configured.start();
    expect(discovery.stops, 3);
    expect(discovery.starts, 2);
    expect(configured.isRunning, true);
  });

  test('发现器关闭失败仍关闭发布器和 HTTP，只允许再次清理', () async {
    final publisher = FakePublisher();
    final discovery = FakeDiscovery();
    final configured = discoveredRuntime(discovery, publisher: publisher);
    final address = await configured.start();
    discovery.failClose = true;
    await expectLater(configured.close(), throwsStateError);
    expect(publisher.closes, 1);
    expect(publisher.isPublished, false);
    expect(configured.isRunning, false);
    expect(configured.address, isNull);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      address.port,
    );
    await replacement.close();
    await expectLater(configured.start(), throwsStateError);
    discovery.failClose = false;
    await configured.close();
    expect(discovery.closes, 2);
    expect(discovery.isBrowsing, false);
  });

  test('发布失败时不启动设备浏览', () async {
    final publisher = FakePublisher()..failPublish = true;
    final discovery = FakeDiscovery();
    final configured = discoveredRuntime(discovery, publisher: publisher);
    await expectLater(configured.start(), throwsStateError);
    expect(discovery.starts, 0);
    expect(discovery.stops, 0);
    expect(publisher.isPublished, false);
    expect(configured.isRunning, false);
  });

  test('HTTP 绑定失败时不发布也不启动浏览', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(occupied.close);
    final publisher = FakePublisher();
    final discovery = FakeDiscovery();
    final configured = discoveredRuntime(
      discovery,
      publisher: publisher,
      port: occupied.port,
    );
    await expectLater(configured.start(), throwsA(isA<SocketException>()));
    expect(publisher.publishes, 0);
    expect(discovery.starts, 0);
  });

  test('浏览启动过程中关闭会等待启动结束，再依次释放所有服务', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final publisher = FakePublisher();
    final discovery = FakeDiscovery()
      ..onStart = () async {
        entered.complete();
        await release.future;
      };
    final configured = discoveredRuntime(discovery, publisher: publisher);
    final starting = configured.start();
    await entered.future;
    final closing = configured.close();
    expect(discovery.closes, 0);
    expect(publisher.closes, 0);
    await expectLater(configured.start(), throwsStateError);
    release.complete();
    final address = await starting;
    await closing;
    expect(discovery.closes, 1);
    expect(discovery.isBrowsing, false);
    expect(publisher.isPublished, false);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      address.port,
    );
    await replacement.close();
  });

  test('尚未启动时关闭也会释放注入的发现器及发布器', () async {
    final publisher = FakePublisher();
    final discovery = FakeDiscovery();
    final configured = discoveredRuntime(discovery, publisher: publisher);
    await configured.close();
    await configured.close();
    expect(discovery.starts, 0);
    expect(discovery.closes, 1);
    expect(publisher.closes, 1);
  });

  test('仅注入发现器时也能正常启动和关闭 HTTP 与浏览', () async {
    final discovery = FakeDiscovery();
    final configured = discoveredRuntime(discovery);
    await configured.start();
    expect(discovery.isBrowsing, true);
    expect((await readMetadata(configured))['terminalId'], sampleId);
    await configured.close();
    expect(discovery.isBrowsing, false);
    expect(configured.address, isNull);
  });

  test('HTTP 可以接收请求后才发布实际端口，发布成功后运行时才就绪', () async {
    final publisher = FakePublisher();
    final configured = publishedRuntime(publisher);
    publisher.onPublish = () async {
      expect(configured.isRunning, false);
      expect(configured.address, isNull);
      expect(publisher.terminalId, sampleId);
      final metadata = await readMetadataAt(
        PeerAddress(host: '127.0.0.1', port: publisher.port!),
      );
      expect(metadata['terminalId'], sampleId);
    };
    final address = await configured.start();
    expect(publisher.port, address.port);
    expect(publisher.isPublished, true);
    expect(configured.isRunning, true);
    expect(configured.address, address);
    expect(configured.isPublished, true);
    expect(configured.publicationError, isNull);
  });

  test('并发启动只发布一次，关闭时先撤销发布再停止 HTTP，重复关闭复用结果', () async {
    final publisher = FakePublisher();
    final configured = publishedRuntime(publisher);
    final addresses = await Future.wait([
      configured.start(),
      configured.start(),
    ]);
    expect(addresses.first, addresses.last);
    expect(publisher.publishes, 1);
    publisher.onClose = () async {
      expect(configured.isRunning, false);
      expect((await readMetadataAt(addresses.first))['terminalId'], sampleId);
    };
    await Future.wait([configured.close(), configured.close()]);
    expect(publisher.closes, 1);
    expect(publisher.isPublished, false);
    expect(configured.address, isNull);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      addresses.first.port,
    );
    await replacement.close();
  });

  test('服务发布失败时撤销残留发布并停止 HTTP，随后允许重新启动', () async {
    final publisher = FakePublisher()..failPublish = true;
    final configured = publishedRuntime(publisher);
    await expectLater(
      configured.start(),
      throwsA(
        isA<StateError>().having((error) => error.message, '异常说明', '模拟服务发布失败'),
      ),
    );
    expect(publisher.unpublishes, 1);
    expect(publisher.isPublished, false);
    expect(configured.isRunning, false);
    expect(configured.address, isNull);
    expect(configured.isPublished, false);
    expect(configured.publicationError, isA<StateError>());
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      publisher.port!,
    );
    await replacement.close();
    publisher.failPublish = false;
    await configured.start();
    expect(publisher.publishes, 2);
    expect(configured.isRunning, true);
    expect(configured.isPublished, true);
    expect(configured.publicationError, isNull);
  });

  test('HTTP 绑定失败时不发布服务，释放被占端口后可重试', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(occupied.close);
    final publisher = FakePublisher();
    final configured = publishedRuntime(publisher, port: occupied.port);
    await expectLater(configured.start(), throwsA(isA<SocketException>()));
    expect(publisher.publishes, 0);
    expect(publisher.unpublishes, 0);
    expect(configured.isRunning, false);
    await occupied.close();
    final address = await configured.start();
    expect(publisher.port, address.port);
    expect(publisher.publishes, 1);
  });

  test('发布进行中收到关闭请求时等待发布完成，随后撤销并阻止新启动', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final publisher = FakePublisher()
      ..onPublish = () async {
        entered.complete();
        await release.future;
      };
    final configured = publishedRuntime(publisher);
    final starting = configured.start();
    await entered.future;
    final closing = configured.close();
    expect(publisher.closes, 0);
    await expectLater(configured.start(), throwsStateError);
    release.complete();
    final address = await starting;
    await closing;
    expect(publisher.closes, 1);
    expect(configured.isRunning, false);
    expect(publisher.isPublished, false);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      address.port,
    );
    await replacement.close();
  });

  test('启动失败且撤销失败时仍停止 HTTP，再次启动须先清理旧发布', () async {
    final publisher = FakePublisher()
      ..failPublish = true
      ..failUnpublish = true;
    final configured = publishedRuntime(publisher);
    await expectLater(configured.start(), throwsStateError);
    expect(configured.address, isNull);
    expect(publisher.isPublished, true);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      publisher.port!,
    );
    await replacement.close();
    await expectLater(configured.start(), throwsStateError);
    expect(publisher.publishes, 1);
    publisher.failPublish = false;
    publisher.failUnpublish = false;
    await configured.start();
    expect(publisher.unpublishes, 3);
    expect(publisher.publishes, 2);
    expect(configured.isRunning, true);
  });

  test('发布器关闭失败仍停止 HTTP，后续只能重试关闭而不能启动', () async {
    final publisher = FakePublisher();
    final configured = publishedRuntime(publisher);
    final address = await configured.start();
    publisher.failClose = true;
    await expectLater(configured.close(), throwsStateError);
    expect(configured.isRunning, false);
    expect(configured.address, isNull);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      address.port,
    );
    await replacement.close();
    await expectLater(configured.start(), throwsStateError);
    publisher.failClose = false;
    await configured.close();
    expect(publisher.closes, 2);
    expect(publisher.isPublished, false);
  });

  test('尚未启动时关闭，也会关闭归运行时持有的发布器', () async {
    final publisher = FakePublisher();
    final configured = publishedRuntime(publisher);
    await configured.close();
    await configured.close();
    expect(publisher.publishes, 0);
    expect(publisher.closes, 1);
    await expectLater(configured.start(), throwsStateError);
  });

  test('启动后通过回环服务提供已恢复的终端身份', () async {
    expect(runtime.address, isNull);
    await runtime.start();
    expect(runtime.isRunning, true);
    expect(runtime.address!.host, InternetAddress.loopbackIPv4.address);
    expect(await readMetadata(runtime), {
      'terminalId': sampleId,
      'name': '书房电脑',
      'platform': 'windows',
      'protocolVersion': 1,
    });
  });

  test('名称保存后立即生效，无需重启运行时', () async {
    final address = await runtime.start();
    await terminal.rename('客厅电脑');
    final metadata = await readMetadata(runtime);
    expect(metadata['name'], '客厅电脑');
    expect(metadata['terminalId'], sampleId);
    expect(runtime.address, address);
  });

  test('运行时传递显式监听地址，并返回实际可读取元数据的地址', () async {
    final requested = InternetAddress('127.0.0.2');
    final configured = AppRuntime(
      terminalRepository: terminal,
      platform: PeerPlatform.windows,
      bindAddress: requested,
    );
    addTearDown(configured.close);
    final address = await configured.start();
    expect(address.host, requested.address);
    expect(configured.address, address);
    expect((await readMetadata(configured))['terminalId'], sampleId);
    await configured.close();
    expect(configured.address, isNull);
    final replacement = await ServerSocket.bind(requested, address.port);
    await replacement.close();
  });

  test('重复启动复用同一监听器，关闭后释放端口', () async {
    final addresses = await Future.wait([runtime.start(), runtime.start()]);
    expect(addresses.first, addresses.last);
    await Future.wait([runtime.close(), runtime.close()]);
    expect(runtime.isRunning, false);
    expect(runtime.address, isNull);
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      addresses.first.port,
    );
    await replacement.close();
    await expectLater(runtime.start(), throwsStateError);
  });

  test('启动过程中关闭，不遗留运行中的监听器', () async {
    final starting = runtime.start();
    final closing = runtime.close();
    await starting;
    await closing;
    expect(runtime.isRunning, false);
    expect(runtime.address, isNull);
  });

  test('绑定失败后，端口释放即可重试', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final fixedPortRuntime = AppRuntime(
      terminalRepository: terminal,
      platform: PeerPlatform.windows,
      port: occupied.port,
    );
    addTearDown(fixedPortRuntime.close);
    try {
      await expectLater(
        fixedPortRuntime.start(),
        throwsA(isA<SocketException>()),
      );
      expect(fixedPortRuntime.isRunning, false);
    } finally {
      await occupied.close();
    }
    await fixedPortRuntime.start();
    expect((await readMetadata(fixedPortRuntime))['terminalId'], sampleId);
  });

  test('运行时关闭时，不代替调用方关闭终端身份仓库', () async {
    await runtime.start();
    await runtime.close();
    await terminal.rename('新名称');
    expect(terminal.identity.name, '新名称');
  });
}
