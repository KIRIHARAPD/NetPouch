import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/app_runtime.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/ports/download_target.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/protocol/shared_catalog_client.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/platform/local_download_target.dart';

const terminalId = '919108f7-52d1-4320-9bac-f847db4148a8';
const shareId = '919108f7-52d1-4320-9bac-f847db4148a9';
const version = '919108f7-52d1-4320-9bac-f847db4148aa';
const abcDigest =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

Peer provider(PeerAddress address) => Peer(
  terminalId: terminalId,
  name: '提供方',
  platform: PeerPlatform.windows,
  protocolVersion: 1,
  addresses: [address],
  isOnline: true,
  lastSeenAt: DateTime.utc(2026),
);
SharedFileMetadata advertised({
  String digest = abcDigest,
  int size = 3,
  String revision = version,
}) => SharedFileMetadata(
  shareId: shareId,
  name: '文件.txt',
  sizeBytes: size,
  version: revision,
  contentSha256: digest,
);

class MemoryTargetFactory implements DownloadTargetFactory {
  final targets = <MemoryTarget>[];
  Future<void> Function()? onWrite;
  @override
  Future<DownloadTarget> create(String destination) async {
    final target = MemoryTarget()..onWrite = onWrite;
    targets.add(target);
    return target;
  }
}

class MemoryTarget implements DownloadTarget {
  final bytes = <int>[];
  bool committed = false;
  bool aborted = false;
  Future<void> Function()? onWrite;
  @override
  Future<void> write(List<int> value) async {
    await onWrite?.call();
    bytes.addAll(value);
  }

  @override
  Future<void> commit({required void Function() checkCancelled}) async {
    checkCancelled();
    committed = true;
  }

  @override
  Future<void> abort() async {
    aborted = true;
    bytes.clear();
  }
}

/// 测试替身仍使用真实 HTTP，清单和内容响应可分别控制，验证客户端不会盲信响应。
class ContentServer {
  ContentServer(this.server, this.metadata);
  final HttpServer server;
  SharedFileMetadata metadata;
  Future<void> Function(HttpRequest)? onContent;
  int contentRequests = 0;
  static Future<ContentServer> start() async {
    final result = ContentServer(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      advertised(),
    );
    result.server.listen((request) async {
      if (request.uri.path == '/v1/shares') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            SharedCatalog(
              terminalId: terminalId,
              files: [result.metadata],
            ).toJson(),
          ),
        );
        await request.response.close();
      } else {
        result.contentRequests++;
        if (result.onContent != null) {
          await result.onContent!(request);
          return;
        }
        result.headers(request.response);
        request.response.add(utf8.encode('abc'));
        await request.response.close();
      }
    });
    return result;
  }

  PeerAddress get address =>
      PeerAddress(host: server.address.address, port: server.port);
  void headers(HttpResponse response) {
    response.headers.contentType = ContentType.binary;
    response.headers.set(FileTransferProtocol.terminalHeader, terminalId);
    response.headers.set(FileTransferProtocol.versionHeader, metadata.version);
    response.headers.set(
      FileTransferProtocol.sizeHeader,
      metadata.sizeBytes.toString(),
    );
    response.headers.set(
      HttpHeaders.etagHeader,
      FileTransferProtocol.etag(metadata.contentSha256!),
    );
  }

  Future<void> close() => server.close(force: true);
}

void main() {
  for (final scenario in [
    (0, false),
    (257 * 1024, false),
    (257 * 1024, true),
  ]) {
    final (size, resume) = scenario;
    test(
      '真实发送与 Windows 保存完成 $size 字节文件${resume ? '（暂停后续传）' : ''}，摘要匹配且不留临时文件',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'netpouch-download-',
        );
        final bytes = List.generate(size, (index) => index & 255);
        final source = await File('${directory.path}/原文件.bin')
            .writeAsBytes(bytes);
        final repository = SharedFilesRepository();
        await repository.addAll([
          SharedFile(
            name: '原文件.bin',
            path: source.path,
            referenceKey: source.path,
            sizeBytes: size,
          ),
        ]);
        final identity = TerminalIdentityRepository(
          identity: const TerminalIdentity(terminalId: terminalId, name: '提供方'),
        );
        final runtime = AppRuntime(
          terminalRepository: identity,
          platform: PeerPlatform.windows,
          sharedFilesRepository: repository,
        );
        final service = FileDownloadService(
          targets: LocalDownloadTargetFactory(),
        );
        try {
          final address = await runtime.start();
          await runtime.sharedSources!.refresh();
          final metadata = (await SharedCatalogClient().fetch(
            address,
            expectedTerminalId: terminalId,
          )).files.single;
          final progress = <int>[];
          final destination = '${directory.path}/接收文件.bin';
          if (resume) {
            final cancellation = TransferCancellation();
            await expectLater(
              service.download(
                provider(address),
                metadata,
                destination: destination,
                cancellation: cancellation,
                onProgress: (received, _) {
                  if (received > 0) cancellation.pause();
                },
              ),
              throwsA(isA<DownloadException>()),
            );
            final partial = service.paused(
              terminalId,
              metadata.shareId,
              metadata.version,
            )!;
            expect(partial.received, greaterThan(0));
            expect(partial.received, lessThan(size));
          }
          final receipt = await service.download(
            provider(address),
            metadata,
            destination: destination,
            resume: resume,
            onProgress: (received, _) => progress.add(received),
          );
          expect(await File(destination).readAsBytes(), bytes);
          expect(receipt.sha256Hex, sha256.convert(bytes).toString());
          expect(progress.first, resume ? greaterThan(0) : 0);
          expect(progress.last, size);
          expect(directory.listSync().whereType<Directory>(), isEmpty);
          expect(await source.readAsBytes(), bytes);
        } finally {
          await service.close();
          await runtime.close();
          await repository.close();
          await identity.close();
          await directory.delete(recursive: true);
        }
      },
    );
  }

  test('内容损坏、长度不足或超长时不提交，清理临时内容', () async {
    for (final content in ['abd', 'ab', 'abcd']) {
      final server = await ContentServer.start();
      final targets = MemoryTargetFactory();
      final service = FileDownloadService(targets: targets);
      server.onContent = (request) async {
        server.headers(request.response);
        request.response.add(utf8.encode(content));
        await request.response.close();
      };
      try {
        await expectLater(
          service.download(
            provider(server.address),
            advertised(),
            destination: '用户选定路径',
          ),
          throwsA(isA<DownloadException>()),
        );
        expect(targets.targets.single.committed, false);
        expect(targets.targets.single.aborted, true);
      } finally {
        await service.close();
        await server.close();
      }
    }
  });

  test('身份、版本或响应范围错误时拒绝提交，不跟随重定向', () async {
    for (final kind in ['身份', '版本', '范围', '重定向']) {
      final server = await ContentServer.start();
      final targets = MemoryTargetFactory();
      final service = FileDownloadService(targets: targets);
      server.onContent = (request) async {
        server.headers(request.response);
        if (kind == '身份') {
          request.response.headers.set(
            FileTransferProtocol.terminalHeader,
            shareId,
          );
        }
        if (kind == '版本') {
          request.response.headers.set(
            FileTransferProtocol.versionHeader,
            terminalId,
          );
        }
        if (kind == '范围') {
          request.response.statusCode = HttpStatus.partialContent;
        }
        if (kind == '重定向') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(HttpHeaders.locationHeader, '/redirect');
        }
        await request.response.close();
      };
      try {
        await expectLater(
          service.download(
            provider(server.address),
            advertised(),
            destination: '用户选定路径',
          ),
          throwsA(isA<DownloadException>()),
        );
        expect(targets.targets.single.aborted, true);
        expect(server.contentRequests, 1);
      } finally {
        await service.close();
        await server.close();
      }
    }
  });

  test('来源版本变化在内容请求前拒绝，不创建目标文件', () async {
    final server = await ContentServer.start()
      ..metadata = advertised(revision: shareId);
    final targets = MemoryTargetFactory();
    final service = FileDownloadService(targets: targets);
    try {
      await expectLater(
        service.download(
          provider(server.address),
          advertised(),
          destination: '用户选定路径',
        ),
        throwsA(isA<DownloadException>()),
      );
      expect(server.contentRequests, 0);
      expect(targets.targets, isEmpty);
    } finally {
      await service.close();
      await server.close();
    }
  });

  test('接收中止主动断开并清理目标，禁止并发任务，关闭后拒绝新下载', () async {
    final server = await ContentServer.start();
    final started = Completer<void>();
    final release = Completer<void>();
    final targets = MemoryTargetFactory()
      ..onWrite = () async {
        if (!started.isCompleted) started.complete();
        await release.future;
      };
    final service = FileDownloadService(targets: targets);
    final cancellation = TransferCancellation();
    final downloading = service.download(
      provider(server.address),
      advertised(),
      destination: '用户选定路径',
      cancellation: cancellation,
    );
    final failure = expectLater(downloading, throwsA(isA<DownloadException>()));
    await started.future;
    await expectLater(
      service.download(
        provider(server.address),
        advertised(),
        destination: '另一个路径',
      ),
      throwsA(isA<DownloadException>()),
    );
    cancellation.cancel();
    release.complete();
    await failure;
    expect(targets.targets.single.aborted, true);
    await service.close();
    await expectLater(
      service.download(
        provider(server.address),
        advertised(),
        destination: '用户选定路径',
      ),
      throwsA(isA<DownloadException>()),
    );
    await server.close();
  });

  test('响应持续无新数据时超时并清理临时文件', () async {
    final server = await ContentServer.start();
    final release = Completer<void>();
    server.onContent = (request) async {
      server.headers(request.response);
      await request.response.flush();
      await release.future;
      try {
        await request.response.close();
      } catch (_) {}
    };
    final targets = MemoryTargetFactory();
    final service = FileDownloadService(
      targets: targets,
      idleTimeout: const Duration(seconds: 1),
    );
    try {
      await expectLater(
        service.download(
          provider(server.address),
          advertised(),
          destination: '用户路径',
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(targets.targets.single.aborted, true);
    } finally {
      release.complete();
      await service.close();
      await server.close();
    }
  });
}
