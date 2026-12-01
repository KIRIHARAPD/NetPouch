import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/protocol/local_http_server.dart';
import 'package:netpouch/core/protocol/terminal_metadata.dart';
import 'package:netpouch/core/protocol/terminal_metadata_client.dart';

const sampleId = '919108f7-52d1-4320-9bac-f847db4148a8';
const otherId = '550e8400-e29b-41d4-a716-446655440000';

Map<String, Object> validJson() => {
  'terminalId': sampleId,
  'name': '书房电脑',
  'platform': 'windows',
  'protocolVersion': 1,
};

TypeMatcher<TerminalMetadataException> failsWith(
  TerminalMetadataError reason,
) => isA<TerminalMetadataException>().having(
  (error) => error.reason,
  'reason',
  reason,
);

Future<PeerAddress> stub(Future<void> Function(HttpRequest) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    try {
      await handler(request);
    } on IOException {
      /* 客户端可能主动取消请求。 */
    }
  });
  return PeerAddress(host: server.address.address, port: server.port);
}

Future<void> writeJson(HttpRequest request, Object? json) async {
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(json));
  await request.response.close();
}

void main() {
  test('协议异常提供中文说明，并保留错误分类及 HTTP 状态码', () {
    const messages = {
      TerminalMetadataError.httpStatus: '终端资料请求失败：HTTP 状态码为 503',
      TerminalMetadataError.invalidResponse: '终端资料响应格式或编码无效',
      TerminalMetadataError.responseTooLarge: '终端资料响应超过大小上限',
      TerminalMetadataError.identityMismatch: '对方终端 ID 与期望值不一致',
      TerminalMetadataError.unsupportedVersion: '不支持对方的协议版本',
    };
    for (final entry in messages.entries) {
      final error = TerminalMetadataException(
        entry.key,
        statusCode: entry.key == TerminalMetadataError.httpStatus ? 503 : null,
      );
      expect(error.reason, entry.key);
      expect(error.message, entry.value);
      expect(error.toString(), entry.value);
      if (entry.key == TerminalMetadataError.httpStatus) {
        expect(error.statusCode, 503);
      }
    }
    expect(
      const TerminalMetadataException(TerminalMetadataError.httpStatus).message,
      '终端资料请求失败：HTTP 状态异常',
    );
  });

  test('请求真实元数据接口，并核对终端身份及版本', () async {
    final server = LocalHttpServer(
      metadataProvider: () => TerminalMetadata(
        terminalId: sampleId,
        name: '书房电脑',
        platform: PeerPlatform.windows,
      ),
    );
    addTearDown(server.stop);
    final metadata = await TerminalMetadataClient().fetch(
      await server.start(),
      expectedTerminalId: sampleId,
    );
    expect(metadata.name, '书房电脑');
    expect(metadata.terminalId, sampleId);
    expect(metadata.protocolVersion, 1);
  });

  test('地址被其他终端复用时拒绝该响应', () async {
    final address = await stub(
      (request) => writeJson(request, validJson()..['terminalId'] = otherId),
    );
    await expectLater(
      TerminalMetadataClient().fetch(address, expectedTerminalId: sampleId),
      throwsA(failsWith(TerminalMetadataError.identityMismatch)),
    );
  });

  test('格式合法的未来协议版本不视为兼容', () async {
    final address = await stub(
      (request) => writeJson(request, validJson()..['protocolVersion'] = 2),
    );
    await expectLater(
      TerminalMetadataClient().fetch(address, expectedTerminalId: sampleId),
      throwsA(failsWith(TerminalMetadataError.unsupportedVersion)),
    );
  });

  test('HTTP 状态异常时为调用方保留状态码', () async {
    final address = await stub((request) async {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
    });
    await expectLater(
      TerminalMetadataClient().fetch(address, expectedTerminalId: sampleId),
      throwsA(
        failsWith(TerminalMetadataError.httpStatus).having(
          (error) => error.statusCode,
          'statusCode',
          HttpStatus.serviceUnavailable,
        ),
      ),
    );
  });

  test('拒绝重定向，不自动访问其他地址', () async {
    var followed = false;
    final target = await stub((request) async {
      followed = true;
      await writeJson(request, validJson());
    });
    final source = await stub((request) async {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set(
        HttpHeaders.locationHeader,
        'http://${target.host}:${target.port}/v1/terminal',
      );
      await request.response.close();
    });
    await expectLater(
      TerminalMetadataClient().fetch(source, expectedTerminalId: sampleId),
      throwsA(failsWith(TerminalMetadataError.httpStatus)),
    );
    expect(followed, false);
  });

  test('内容类型、编码或 JSON 无效时报告响应错误', () async {
    final wrongType = await stub((request) async {
      request.response.headers.contentType = ContentType.text;
      request.response.write(jsonEncode(validJson()));
      await request.response.close();
    });
    final badJson = await stub((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write('{broken');
      await request.response.close();
    });
    final wrongCharset = await stub((request) async {
      request.response.headers.contentType = ContentType(
        'application',
        'json',
        charset: 'utf-16',
      );
      request.response.add(utf8.encode(jsonEncode(validJson())));
      await request.response.close();
    });
    final badUtf8 = await stub((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.add([0xff]);
      await request.response.close();
    });
    for (final address in [wrongType, badJson, wrongCharset, badUtf8]) {
      await expectLater(
        TerminalMetadataClient().fetch(address, expectedTerminalId: sampleId),
        throwsA(failsWith(TerminalMetadataError.invalidResponse)),
      );
    }
  });

  test('JSON 格式正确但缺少必填字段时仍拒绝响应', () async {
    final address = await stub((request) => writeJson(request, {'name': '本机'}));
    await expectLater(
      TerminalMetadataClient().fetch(address, expectedTerminalId: sampleId),
      throwsA(failsWith(TerminalMetadataError.invalidResponse)),
    );
  });

  test('声明长度及分块响应均遵循字节数上限', () async {
    final declared = await stub((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.contentLength = 256;
      request.response.add(List.filled(256, 32));
      await request.response.close();
    });
    final chunked = await stub((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.add(List.filled(256, 32));
      await request.response.close();
    });
    for (final address in [declared, chunked]) {
      await expectLater(
        TerminalMetadataClient(maxResponseBytes: 64)
            .fetch(address, expectedTerminalId: sampleId),
        throwsA(failsWith(TerminalMetadataError.responseTooLarge)),
      );
    }
  });

  test('响应迟迟未到时触发整体请求超时', () async {
    final address = await stub((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await writeJson(request, validJson());
    });
    await expectLater(
      TerminalMetadataClient(timeout: const Duration(milliseconds: 50))
          .fetch(address, expectedTerminalId: sampleId),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('整体超时也覆盖未接收完的流式响应正文', () async {
    final address = await stub((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write('{');
      await request.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      request.response.write('}');
      await request.response.close();
    });
    await expectLater(
      TerminalMetadataClient(timeout: const Duration(milliseconds: 50))
          .fetch(address, expectedTerminalId: sampleId),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('连接失败时保留套接字异常', () async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final address = PeerAddress(
      host: socket.address.address,
      port: socket.port,
    );
    await socket.close();
    await expectLater(
      TerminalMetadataClient().fetch(address, expectedTerminalId: sampleId),
      throwsA(isA<SocketException>()),
    );
  });

  test('未知平台保留为未知，不误判为 iOS', () async {
    final address = await stub(
      (request) => writeJson(request, validJson()..['platform'] = 'future-os'),
    );
    expect(
      (await TerminalMetadataClient().fetch(
        address,
        expectedTerminalId: sampleId,
      )).platform,
      PeerPlatform.unknown,
    );
  });

  test('期望终端 ID 无效时，在发送请求前报错', () async {
    var requested = false;
    final address = await stub((request) async {
      requested = true;
      await writeJson(request, validJson());
    });
    await expectLater(
      TerminalMetadataClient().fetch(address, expectedTerminalId: 'bad'),
      throwsArgumentError,
    );
    expect(requested, false);
    expect(
      () => TerminalMetadataClient(timeout: Duration.zero),
      throwsArgumentError,
    );
    expect(
      () => TerminalMetadataClient(maxResponseBytes: 0),
      throwsArgumentError,
    );
  });
}
