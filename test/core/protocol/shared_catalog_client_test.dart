import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/protocol/local_http_server.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/protocol/shared_catalog_client.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';

import 'local_http_server_test.dart' show metadata, sampleId;
import 'shared_catalog_test.dart' show file;

void main() {
  test('真实 HTTP 清单随共享增删更新', () async {
    final files = SharedFilesRepository();
    final server = LocalHttpServer(
      metadataProvider: metadata,
      catalogProvider: () => SharedCatalog(
        terminalId: sampleId,
        files: files.files.map(SharedFileMetadata.fromLocal),
      ),
    );
    addTearDown(server.stop);
    final address = await server.start();
    final client = SharedCatalogClient();
    expect(
      (await client.fetch(address, expectedTerminalId: sampleId)).files,
      isEmpty,
    );
    await files.addAll([file]);
    expect(
      (await client.fetch(
        address,
        expectedTerminalId: sampleId,
      )).files.single.name,
      file.name,
    );
    await files.remove(file);
    expect(
      (await client.fetch(address, expectedTerminalId: sampleId)).files,
      isEmpty,
    );
  });

  Future<PeerAddress> serve(Future<void> Function(HttpRequest) handle) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await handle(request);
    });
    return PeerAddress(host: server.address.address, port: server.port);
  }

  test('拒绝其他终端身份与不兼容协议版本', () async {
    for (final value in [
      SharedCatalog(
        terminalId: '919108f7-52d1-4320-9bac-f847db4148a9',
        files: [],
      ),
      SharedCatalog(terminalId: sampleId, protocolVersion: 2, files: []),
    ]) {
      final address = await serve((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(value.toJson()));
        await request.response.close();
      });
      await expectLater(
        SharedCatalogClient().fetch(address, expectedTerminalId: sampleId),
        throwsA(isA<SharedCatalogException>()),
      );
    }
  });

  test('不跟随重定向，拒绝非成功或非 JSON 响应', () async {
    var redirected = 0;
    for (final status in [
      HttpStatus.found,
      HttpStatus.notFound,
      HttpStatus.ok,
    ]) {
      final address = await serve((request) async {
        if (request.uri.path == '/other') redirected++;
        request.response.statusCode = status;
        request.response.headers.set(HttpHeaders.locationHeader, '/other');
        request.response.headers.contentType = ContentType.text;
        await request.response.close();
      });
      await expectLater(
        SharedCatalogClient().fetch(address, expectedTerminalId: sampleId),
        throwsA(isA<SharedCatalogException>()),
      );
    }
    expect(redirected, 0);
  });

  test('已知长度和分块响应均受字节上限约束', () async {
    for (final chunked in [false, true]) {
      final address = await serve((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        final bytes = utf8.encode(
          jsonEncode(SharedCatalog(terminalId: sampleId, files: []).toJson()),
        );
        if (!chunked) response.contentLength = bytes.length;
        response.add(bytes);
        await response.close();
      });
      await expectLater(
        SharedCatalogClient(maxResponseBytes: 8)
            .fetch(address, expectedTerminalId: sampleId),
        throwsA(isA<SharedCatalogException>()),
      );
    }
  });

  test('拒绝无效 JSON 与非 UTF-8 编码', () async {
    for (final invalidEncoding in [false, true]) {
      final address = await serve((request) async {
        request.response.headers.contentType = ContentType(
          'application',
          'json',
          charset: invalidEncoding ? 'iso-8859-1' : 'utf-8',
        );
        request.response.add(utf8.encode('无效内容'));
        await request.response.close();
      });
      await expectLater(
        SharedCatalogClient().fetch(address, expectedTerminalId: sampleId),
        throwsA(isA<SharedCatalogException>()),
      );
    }
  });

  test('等待响应头也受总超时约束', () async {
    final requests = <HttpRequest>[];
    final address = await serve((request) async {
      requests.add(request);
    });
    await expectLater(
      SharedCatalogClient(timeout: const Duration(milliseconds: 100))
          .fetch(address, expectedTerminalId: sampleId),
      throwsA(isA<TimeoutException>()),
    );
    expect(requests, hasLength(1));
  });
}
