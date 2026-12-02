import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/app_runtime.dart';
import 'package:netpouch/core/models/file_subscription.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/protocol/shared_catalog_client.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/sharing/shared_sources_service.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';

import '../core/transfer/file_download_test.dart'
    show terminalId, provider, MemoryTargetFactory;

void main() {
  test('默认运行时自动检测修改替换删除与恢复，持久化新版本，旧订阅和 Range 不混写', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-source-version-',
    );
    final file = await File('${directory.path}/原文件.txt').writeAsString('abc');
    final store = SharedFilesJsonStore(
      File('${directory.path}/data/shared_files.json'),
    );
    final repository = SharedFilesRepository(store: store);
    await repository.addAll([
      SharedFile(
        name: '原文件.txt',
        path: file.path,
        referenceKey: file.path,
        sizeBytes: 3,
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
    final subscriptions = SubscriptionSourcesViewModel();
    final targets = MemoryTargetFactory();
    final downloads = FileDownloadService(targets: targets);
    try {
      final address = await runtime.start();
      await runtime.sharedSources!.refresh();
      final client = SharedCatalogClient();
      Future<SharedFileMetadata> until(
        bool Function(SharedFileMetadata) condition,
      ) async {
        final deadline = Stopwatch()..start();
        while (deadline.elapsed < const Duration(seconds: 8)) {
          final metadata = (await client.fetch(
            address,
            expectedTerminalId: terminalId,
          )).files.single;
          if (condition(metadata)) return metadata;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        throw StateError('等待源文件自动检查完成超时');
      }

      final before = await until((file) => file.available);
      final saved = FileSubscription(
        sourceTerminalId: terminalId,
        sourceName: '提供方',
        sourcePlatform: PeerPlatform.windows,
        file: before,
        createdAt: DateTime.utc(2026),
      );
      subscriptions.update(peers: [provider(address)], subscriptions: [saved]);
      await subscriptions.refresh();
      expect(subscriptions.status(saved), SubscriptionSourceStatus.shared);
      // 之后不调用共享端 refresh，变化只能来自运行时默认监听或元数据兜底。
      await file.writeAsString('abd');
      final changed = await until(
        (file) =>
            file.available &&
            file.contentSha256 == sha256.convert([97, 98, 100]).toString(),
      );
      expect(changed.shareId, before.shareId);
      expect(changed.version, isNot(before.version));
      expect(changed.sizeBytes, before.sizeBytes);
      await subscriptions.refresh();
      expect(subscriptions.status(saved), SubscriptionSourceStatus.changed);
      expect(saved.file.version, before.version);
      await expectLater(
        downloads.download(provider(address), before, destination: '不应创建的目标'),
        throwsA(
          isA<DownloadException>().having(
            (e) => e.message,
            '旧版本提示',
            contains('更新'),
          ),
        ),
      );
      expect(targets.targets, isEmpty);
      final http = HttpClient()..findProxy = (_) => 'DIRECT';
      try {
        final request = await http.getUrl(
          Uri(
            scheme: 'http',
            host: address.host,
            port: address.port,
            path: '/v1/shares/${before.shareId}/content',
          ),
        );
        request.headers.set(FileTransferProtocol.terminalHeader, terminalId);
        request.headers.set(FileTransferProtocol.versionHeader, before.version);
        request.headers.set(
          HttpHeaders.ifMatchHeader,
          FileTransferProtocol.etag(before.contentSha256!),
        );
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=1-');
        final response = await request.close();
        expect(response.statusCode, HttpStatus.preconditionFailed);
        await response.drain<void>();
      } finally {
        http.close(force: true);
      }
      await file.rename('${directory.path}/旧副本.txt');
      await File('${directory.path}/编辑器临时文件').writeAsString('12345');
      await File('${directory.path}/编辑器临时文件').rename(file.path);
      final replaced = await until(
        (file) =>
            file.available &&
            file.sizeBytes == 5 &&
            file.version != changed.version,
      );
      expect(replaced.shareId, before.shareId);
      await file.delete();
      final missing = await until(
        (file) =>
            !file.available &&
            runtime.sharedSources!.statusOf(file.shareId) ==
                SharedSourceStatus.unavailable,
      );
      expect(missing.shareId, before.shareId);
      expect(missing.contentSha256, isNull);
      expect(repository.files, hasLength(1));
      await file.writeAsString('恢复后的内容');
      final restored = await until(
        (file) => file.available && file.version != replaced.version,
      );
      expect(restored.shareId, before.shareId);
      expect((await store.load()).single.version, restored.version);
      expect((await store.load()).single.contentSha256, restored.contentSha256);
      expect(saved.file.version, before.version);
    } finally {
      subscriptions.dispose();
      await downloads.close();
      await runtime.close();
      await repository.close();
      await identity.close();
      await directory.delete(recursive: true);
    }
  });
}
