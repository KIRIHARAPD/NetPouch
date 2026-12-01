import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/protocol/local_http_server.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';

import 'local_http_server_test.dart' show metadata, requestMetadata, sampleId;

const file = SharedFile(
  name: '私密照片.png',
  path: 'C:/不公开的目录/私密照片.png',
  referenceKey: '不公开的规范化引用',
  sizeBytes: 123,
);

void main() {
  test('公开清单只包含协议字段，完整路径及本机引用不会泄露', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([file]);
    final catalog = SharedCatalog(
      terminalId: sampleId,
      files: repository.files.map(SharedFileMetadata.fromLocal),
    );
    final encoded = jsonEncode(catalog.toJson());
    expect(encoded, isNot(contains(file.path)));
    expect(encoded, isNot(contains(file.referenceKey)));
    expect(catalog.toJson().keys, ['terminalId', 'protocolVersion', 'files']);
    expect(catalog.files.single.toJson().keys, [
      'shareId',
      'name',
      'sizeBytes',
      'version',
    ]);
    final decoded = SharedCatalog.fromJson(jsonDecode(encoded));
    expect(decoded.files.single.shareId, repository.files.single.shareId);
    expect(decoded.files.single.name, file.name);
    expect(() => decoded.files.clear(), throwsUnsupportedError);
  });

  test('清单拒绝重复 ID、非法类型、路径名及缺失身份', () async {
    final identified = file.identified();
    final entry = SharedFileMetadata.fromLocal(identified);
    expect(() => SharedFileMetadata.fromLocal(file), throwsFormatException);
    expect(
      () => SharedCatalog(terminalId: sampleId, files: [entry, entry]),
      throwsFormatException,
    );
    for (final change in [
      {'shareId': '无效'},
      {'name': '../路径'},
      {'name': ''},
      {'sizeBytes': -1},
      {'sizeBytes': 1.5},
      {'version': null},
    ]) {
      expect(
        () => SharedFileMetadata.fromJson({...entry.toJson(), ...change}),
        throwsFormatException,
      );
    }
  });

  test('HTTP 清单反映最新已提交增删，GET 不提供任何原文件内容', () async {
    final repository = SharedFilesRepository();
    final server = LocalHttpServer(
      metadataProvider: metadata,
      catalogProvider: () => SharedCatalog(
        terminalId: sampleId,
        files: repository.files.map(SharedFileMetadata.fromLocal),
      ),
    );
    addTearDown(server.stop);
    await server.start();
    Future<SharedCatalog> read() async {
      final response = await requestMetadata(server, path: '/v1/shares');
      expect(response.statusCode, HttpStatus.ok);
      expect(
        response.headers.value(HttpHeaders.cacheControlHeader),
        'no-store',
      );
      return SharedCatalog.fromJson(
        jsonDecode(await response.transform(utf8.decoder).join()),
      );
    }

    expect((await read()).files, isEmpty);
    await repository.addAll([file]);
    expect((await read()).files.single.name, file.name);
    await repository.remove(file);
    expect((await read()).files, isEmpty);
  });

  test('清单路由只允许 GET，提供器失败不返回半份清单', () async {
    var calls = 0;
    final server = LocalHttpServer(
      metadataProvider: metadata,
      catalogProvider: () {
        calls++;
        throw StateError('模拟清单读取失败');
      },
    );
    addTearDown(server.stop);
    await server.start();
    final post = await requestMetadata(
      server,
      method: 'POST',
      path: '/v1/shares',
    );
    expect(post.statusCode, HttpStatus.methodNotAllowed);
    expect(post.headers.value(HttpHeaders.allowHeader), 'GET');
    await post.drain<void>();
    expect(calls, 0);
    final failed = await requestMetadata(server, path: '/v1/shares');
    expect(failed.statusCode, HttpStatus.internalServerError);
    expect(await failed.transform(utf8.decoder).join(), isEmpty);
  });
}
