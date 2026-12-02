import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/ports/source_file_access.dart';
import 'package:netpouch/core/protocol/local_http_server.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/file_content_sender.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';

import '../protocol/local_http_server_test.dart' show metadata;
import '../sharing/source_file_inspector_test.dart'
    show MemorySourceAccess, stamp;
import 'file_download_test.dart'
    show
        terminalId,
        shareId,
        version,
        abcDigest,
        advertised,
        provider,
        MemoryTargetFactory;

class AccessStub implements SourceFileAccess {
  final readers = <MemorySourceAccess>[];
  List<int> bytes = [97, 98, 99];
  Future<void> Function()? onRead;
  @override
  Future<SourceFileStamp> probe(String path) async => stamp(3);
  @override
  Future<SourceFileReader> open(String path) async {
    final reader = MemorySourceAccess(bytes)..onRead = onRead;
    readers.add(reader);
    return reader;
  }
}

void main() {
  late SharedFilesRepository repository;
  late AccessStub access;
  late FileContentSender sender;
  late LocalHttpServer server;
  late Object sourceGeneration;
  setUp(() async {
    repository = SharedFilesRepository();
    await repository.addAll([
      const SharedFile(
        name: '文件.txt',
        path: '只在本机解析的路径',
        referenceKey: '本机引用',
        sizeBytes: 3,
        shareId: shareId,
        version: version,
        contentSha256: abcDigest,
      ),
    ]);
    access = AccessStub();
    sourceGeneration = Object();
    sender = FileContentSender(
      repository: repository,
      access: access,
      terminalId: terminalId,
      isAvailable: (_) => true,
      sourceRevision: (_) => sourceGeneration,
    );
    server = LocalHttpServer(
      metadataProvider: metadata,
      contentHandler: sender.handle,
      catalogProvider: () => SharedCatalog(
        terminalId: terminalId,
        files: repository.files.map(SharedFileMetadata.fromLocal),
      ),
    );
    await server.start();
  });
  tearDown(() async {
    await sender.close();
    await server.stop();
    await repository.close();
  });

  Future<HttpClientResponse> request(
    HttpClient client, {
    String? path,
    String method = 'GET',
    String id = terminalId,
    String revision = version,
    String? range,
  }) async {
    final address = server.address!;
    final request = await client.openUrl(
      method,
      Uri(
        scheme: 'http',
        host: address.host,
        port: address.port,
        path: path ?? '/v1/shares/$shareId/content',
      ),
    );
    request.headers.set(FileTransferProtocol.terminalHeader, id);
    request.headers.set(FileTransferProtocol.versionHeader, revision);
    request.headers.set(
      HttpHeaders.ifMatchHeader,
      FileTransferProtocol.etag(abcDigest),
    );
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    return request.close();
  }

  test('拒绝路径、非 GET、旧版本和无效 Range 请求，不打开源文件', () async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      for (final entry in [
        (
          await request(client, path: '/v1/shares/原始路径/content'),
          HttpStatus.notFound,
        ),
        (await request(client, method: 'POST'), HttpStatus.methodNotAllowed),
        (
          await request(client, revision: terminalId),
          HttpStatus.preconditionFailed,
        ),
        (await request(client, id: shareId), HttpStatus.conflict),
        (
          await request(client, range: 'bytes=99-'),
          HttpStatus.requestedRangeNotSatisfiable,
        ),
      ]) {
        expect(entry.$1.statusCode, entry.$2);
        await entry.$1.drain<void>();
      }
      expect(access.readers, isEmpty);
    } finally {
      client.close(force: true);
    }
  });

  test('顺序区段返回正确的 206、范围和实际字节，完成后关闭句柄', () async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      for (final item in [
        ('bytes=1-', 'bytes 1-2/3', [98, 99]),
        ('bytes=0-0', 'bytes 0-0/3', [97]),
        ('bytes=2-99', 'bytes 2-2/3', [99]),
      ]) {
        final response = await request(client, range: item.$1);
        expect(response.statusCode, HttpStatus.partialContent);
        expect(response.headers.value(HttpHeaders.contentRangeHeader), item.$2);
        expect(response.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
        expect(await response.expand((chunk) => chunk).toList(), item.$3);
      }
      expect(access.readers.map((reader) => reader.closes), [1, 1, 1]);
    } finally {
      client.close(force: true);
    }
  });

  test('同版本再次检查后读取代次不同，旧传输必须中断且不能提交', () async {
    access.onRead = () async {
      sourceGeneration = Object();
    };
    final targets = MemoryTargetFactory();
    final service = FileDownloadService(targets: targets);
    try {
      await expectLater(
        service.download(
          provider(server.address!),
          advertised(),
          destination: '用户目标',
        ),
        throwsA(
          anyOf(
            isA<HttpException>(),
            isA<SocketException>(),
            isA<DownloadException>(),
          ),
        ),
      );
      expect(targets.targets.single.committed, false);
      expect(targets.targets.single.aborted, true);
      expect(access.readers.single.closes, 1);
    } finally {
      await service.close();
    }
  });

  test('发送期间内容与摘要不符则中断分块响应，接收端不得提交', () async {
    access.bytes = [97, 98, 100];
    final targets = MemoryTargetFactory();
    final service = FileDownloadService(
      targets: targets,
      idleTimeout: const Duration(seconds: 2),
    );
    try {
      await expectLater(
        service.download(
          provider(server.address!),
          advertised(),
          destination: '用户目标',
        ),
        throwsA(
          anyOf(
            isA<HttpException>(),
            isA<SocketException>(),
            isA<DownloadException>(),
          ),
        ),
      );
      expect(targets.targets.single.committed, false);
      expect(targets.targets.single.aborted, true);
      expect(access.readers.single.closes, 1);
    } finally {
      await service.close();
    }
  });

  test('发送读取中撤销登记即中止，迟到字节不能继续作为成功响应', () async {
    access.onRead = () async {
      if (repository.files.isNotEmpty) {
        await repository.remove(repository.files.single);
      }
    };
    final targets = MemoryTargetFactory();
    final service = FileDownloadService(
      targets: targets,
      idleTimeout: const Duration(seconds: 2),
    );
    try {
      await expectLater(
        service.download(
          provider(server.address!),
          advertised(),
          destination: '用户目标',
        ),
        throwsA(
          anyOf(
            isA<HttpException>(),
            isA<SocketException>(),
            isA<DownloadException>(),
          ),
        ),
      );
      expect(targets.targets.single.aborted, true);
      expect(access.readers.single.closes, 1);
    } finally {
      await service.close();
    }
  });

  test('最多同时发送两个文件，超出时拒绝，完成后释放全部句柄', () async {
    final twoReads = Completer<void>();
    final release = Completer<void>();
    var started = 0;
    access.onRead = () async {
      started++;
      if (started == 2) twoReads.complete();
      await release.future;
    };
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final first = request(client);
      final second = request(client);
      await twoReads.future;
      final third = await request(client);
      expect(third.statusCode, HttpStatus.serviceUnavailable);
      await third.drain<void>();
      release.complete();
      for (final response in await Future.wait([first, second])) {
        expect(await response.expand((chunk) => chunk).toList(), [97, 98, 99]);
      }
      expect(access.readers.map((reader) => reader.closes), [1, 1]);
    } finally {
      if (!release.isCompleted) release.complete();
      client.close(force: true);
    }
  });

  test('提供方关闭会中断响应并等待读取句柄释放', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    access.onRead = () async {
      if (!started.isCompleted) started.complete();
      await release.future;
    };
    final service = FileDownloadService(targets: MemoryTargetFactory());
    final failure = expectLater(
      service.download(
        provider(server.address!),
        advertised(),
        destination: '用户路径',
      ),
      throwsA(
        anyOf(
          isA<HttpException>(),
          isA<SocketException>(),
          isA<DownloadException>(),
        ),
      ),
    );
    await started.future;
    var closed = false;
    final closing = sender.close().then((_) {
      closed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(closed, false);
    release.complete();
    await Future.wait([failure, closing]);
    expect(access.readers.single.closes, 1);
    await service.close();
  });
}
