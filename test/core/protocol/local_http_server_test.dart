import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/protocol/local_http_server.dart';
import 'package:netpouch/core/protocol/terminal_metadata.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/terminal_identity.dart';

const sampleId = '919108f7-52d1-4320-9bac-f847db4148a8';

TerminalMetadata metadata() => TerminalMetadata.fromIdentity(
  const TerminalIdentity(terminalId: sampleId, name: '书房电脑'),
  platform: PeerPlatform.windows,
);

Future<HttpClientResponse> requestMetadata(
  LocalHttpServer server, {
  String method = 'GET',
  String path = '/v1/terminal',
}) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  addTearDown(() => client.close(force: true));
  final address = server.address!;
  final request = await client.openUrl(
    method,
    Uri(scheme: 'http', host: address.host, port: address.port, path: path),
  );
  return request.close();
}

void main() {
  test('GET 终端元数据接口仅以 UTF-8 JSON 返回公开字段', () async {
    final server = LocalHttpServer(metadataProvider: metadata);
    addTearDown(server.stop);
    await server.start();
    final response = await requestMetadata(server);
    final bytes = await response.expand((chunk) => chunk).toList();
    expect(response.statusCode, HttpStatus.ok);
    expect(response.headers.contentType?.mimeType, 'application/json');
    expect(response.headers.contentType?.charset, 'utf-8');
    expect(response.headers.value(HttpHeaders.cacheControlHeader), 'no-store');
    expect(response.contentLength, bytes.length);
    expect(jsonDecode(utf8.decode(bytes)), {
      'terminalId': sampleId,
      'name': '书房电脑',
      'platform': 'windows',
      'protocolVersion': 1,
    });
  });

  test('保存名称后立即反映新名称，不更换 ID 或重启服务', () async {
    var identity = const TerminalIdentity(terminalId: sampleId, name: '书房电脑');
    final server = LocalHttpServer(
      metadataProvider: () => TerminalMetadata.fromIdentity(
        identity,
        platform: PeerPlatform.windows,
      ),
    );
    addTearDown(server.stop);
    final address = await server.start();
    final before = jsonDecode(
      await (await requestMetadata(server)).transform(utf8.decoder).join(),
    );
    identity = const TerminalIdentity(terminalId: sampleId, name: '客厅电脑');
    final after = jsonDecode(
      await (await requestMetadata(server)).transform(utf8.decoder).join(),
    );
    expect(before['name'], '书房电脑');
    expect(after['name'], '客厅电脑');
    expect(after['terminalId'], before['terminalId']);
    expect(server.address, address);
  });

  test('元数据路由为只读，POST 请求不调用资料提供方法', () async {
    var reads = 0;
    final server = LocalHttpServer(
      metadataProvider: () {
        reads++;
        return metadata();
      },
    );
    addTearDown(server.stop);
    await server.start();
    final response = await requestMetadata(server, method: 'POST');
    expect(response.statusCode, HttpStatus.methodNotAllowed);
    expect(response.headers.value(HttpHeaders.allowHeader), 'GET');
    expect(await response.transform(utf8.decoder).join(), isEmpty);
    expect(reads, 0);
  });

  test('未知 API 版本返回 404，不公开终端元数据', () async {
    var reads = 0;
    final server = LocalHttpServer(
      metadataProvider: () {
        reads++;
        return metadata();
      },
    );
    addTearDown(server.stop);
    await server.start();
    final response = await requestMetadata(server, path: '/v2/terminal');
    expect(response.statusCode, HttpStatus.notFound);
    expect(await response.transform(utf8.decoder).join(), isEmpty);
    expect(reads, 0);
  });

  test('资料读取失败时不返回内部细节，后续请求仍可成功', () async {
    var fail = true;
    final server = LocalHttpServer(
      metadataProvider: () {
        if (fail) {
          throw StateError('本机私有路径及内部实现细节');
        }
        return metadata();
      },
    );
    addTearDown(server.stop);
    await server.start();
    final failed = await requestMetadata(server);
    expect(failed.statusCode, HttpStatus.internalServerError);
    expect(await failed.transform(utf8.decoder).join(), isEmpty);
    fail = false;
    final retried = await requestMetadata(server);
    expect(retried.statusCode, HttpStatus.ok);
    await retried.drain<void>();
    expect(server.isRunning, true);
  });

  test('元数据拒绝无效必填字段，并明确保留平台代码', () {
    expect(
      () => TerminalMetadata(
        terminalId: 'bad',
        name: '本机',
        platform: PeerPlatform.windows,
      ),
      throwsArgumentError,
    );
    expect(
      () => TerminalMetadata(
        terminalId: sampleId,
        name: ' ',
        platform: PeerPlatform.windows,
      ),
      throwsArgumentError,
    );
    expect(
      () => TerminalMetadata(
        terminalId: sampleId,
        name: '本机',
        platform: PeerPlatform.windows,
        protocolVersion: 0,
      ),
      throwsArgumentError,
    );
    final ipad = TerminalMetadata.fromIdentity(
      const TerminalIdentity(terminalId: sampleId, name: '平板'),
      platform: PeerPlatform.ipados,
    );
    expect(ipad.toJson()['platform'], 'ipados');
  });

  test('在回环地址启动，并返回操作系统实际分配的端口', () async {
    final server = LocalHttpServer(metadataProvider: metadata);
    addTearDown(server.stop);
    expect(server.isRunning, false);
    expect(server.address, isNull);

    final address = await server.start();
    expect(address.host, InternetAddress.loopbackIPv4.address);
    expect(address.port, inInclusiveRange(1, 65535));
    expect(server.address, address);
    expect(server.isRunning, true);
  });

  test('并发启动复用同一个监听器', () async {
    final server = LocalHttpServer(metadataProvider: metadata);
    addTearDown(server.stop);
    final addresses = await Future.wait(
      List.generate(5, (_) => server.start()),
    );
    expect(addresses.toSet().length, 1);
    expect(server.address, addresses.first);
  });

  test('显式 IPv4 地址用于实际监听，停止释放端口，重启保留地址配置', () async {
    final requested = InternetAddress('127.0.0.2');
    final server = LocalHttpServer(
      metadataProvider: metadata,
      bindAddress: requested,
    );
    addTearDown(server.stop);
    final address = await server.start();
    expect(address.host, requested.address);
    final response = await requestMetadata(server);
    expect(response.statusCode, HttpStatus.ok);
    expect(
      jsonDecode(await response.transform(utf8.decoder).join())['terminalId'],
      sampleId,
    );
    await server.stop();
    expect(server.address, isNull);
    final replacement = await ServerSocket.bind(requested, address.port);
    await replacement.close();
    expect((await server.start()).host, requested.address);
  });

  test('显式 IPv6 回环地址能读取元数据，停止后释放 IPv6 端口', () async {
    final server = LocalHttpServer(
      metadataProvider: metadata,
      bindAddress: InternetAddress.loopbackIPv6,
    );
    addTearDown(server.stop);
    final address = await server.start();
    expect(address.host, InternetAddress.loopbackIPv6.address);
    final response = await requestMetadata(server);
    expect(response.statusCode, HttpStatus.ok);
    await response.drain<void>();
    await server.stop();
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv6,
      address.port,
      v6Only: true,
    );
    await replacement.close();
  });

  test('拒绝未指定、组播及广播地址，避免把它们作为连接目标返回', () {
    for (final address in [
      InternetAddress.anyIPv4,
      InternetAddress.anyIPv6,
      InternetAddress('224.0.0.251'),
      InternetAddress('ff02::fb'),
      InternetAddress('255.255.255.255'),
    ]) {
      expect(
        () => LocalHttpServer(metadataProvider: metadata, bindAddress: address),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            '异常说明',
            contains('具体的本机单播地址'),
          ),
        ),
      );
    }
  });

  test('启动前和重复关闭后均可安全调用停止', () async {
    final server = LocalHttpServer(metadataProvider: metadata);
    await server.stop();
    await server.start();
    await Future.wait([server.stop(), server.stop()]);
    expect(server.isRunning, false);
    expect(server.address, isNull);
  });

  test('启动中发出的停止操作在绑定后执行，并释放监听器', () async {
    final server = LocalHttpServer(metadataProvider: metadata);
    addTearDown(server.stop);
    final starting = server.start();
    final stopping = server.stop();
    await starting;
    await stopping;
    expect(server.isRunning, false);
    expect(server.address, isNull);
  });

  test('关闭后释放端口，服务可重新启动', () async {
    final server = LocalHttpServer(metadataProvider: metadata);
    addTearDown(server.stop);
    final address = await server.start();
    await server.stop();
    final replacement = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      address.port,
    );
    await replacement.close();
    expect((await server.start()).port, greaterThan(0));
  });

  test('端口被占用时启动失败，但不影响后续重试', () async {
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final server = LocalHttpServer(
      metadataProvider: metadata,
      port: occupied.port,
    );
    addTearDown(server.stop);
    try {
      await expectLater(server.start(), throwsA(isA<SocketException>()));
      expect(server.isRunning, false);
      expect(server.address, isNull);
    } finally {
      await occupied.close();
    }
    expect((await server.start()).port, server.address!.port);
  });

  test('未知路由返回空的 404 响应，不公开本机数据', () async {
    final server = LocalHttpServer(metadataProvider: metadata);
    addTearDown(server.stop);
    final address = await server.start();
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(
      Uri(
        scheme: 'http',
        host: address.host,
        port: address.port,
        path: '/anything',
      ),
    );
    final response = await request.close();
    expect(response.statusCode, HttpStatus.notFound);
    expect(response.contentLength, 0);
    expect(await response.expand((chunk) => chunk).toList(), isEmpty);
  });

  test('拒绝无效的监听端口', () {
    expect(
      () => LocalHttpServer(metadataProvider: metadata, port: -1),
      throwsRangeError,
    );
    expect(
      () => LocalHttpServer(metadataProvider: metadata, port: 65536),
      throwsRangeError,
    );
  });
}
