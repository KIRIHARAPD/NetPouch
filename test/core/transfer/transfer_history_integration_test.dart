import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/app_runtime.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/protocol/shared_catalog_client.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/core/transfer/transfer_history_repository.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/storage/download_checkpoints_json_store.dart';
import 'package:netpouch/storage/transfer_history_json_store.dart';

import 'file_download_test.dart'
    show ContentServer, advertised, provider, terminalId, shareId, version;
import 'transfer_history_repository_test.dart'
    show clientId, historyTaskId, MemoryHistoryStore;
import '../../features/workspace/downloads_view_model_test.dart'
    show PickerStub;
import 'save_completed_test.dart' show savedSubscription;
import '../../features/workspace/subscription_update_save_test.dart'
    show UpdateHarness;
import '../../features/workspace/subscription_overwrite_test.dart'
    show overwrite;

/// 使用真实 HTTP 与 Windows 接收文件，两侧分别持有历史存储，不借用同一份记录。
class HistoryWireHarness {
  HistoryWireHarness(this.directory);
  final Directory directory;
  late SharedFilesRepository shared;
  late TerminalIdentityRepository identity;
  late AppRuntime runtime;
  late TransferHistoryRepository sender;
  late TransferHistoryRepository receiver;
  late FileDownloadService service;
  late SharedFileMetadata file;
  late Peer peer;
  String get destination => '${directory.path}/接收.bin';
  TransferHistoryJsonStore get receiveStore =>
      TransferHistoryJsonStore(File('${directory.path}/receiver.json'));
  DownloadCheckpointsJsonStore get checkpoints =>
      DownloadCheckpointsJsonStore(File('${directory.path}/checkpoints.json'));
  static Future<HistoryWireHarness> start({
    int size = 196613,
    MemoryHistoryStore? senderStore,
    MemoryHistoryStore? receiverStore,
  }) async {
    final h = HistoryWireHarness(
      await Directory.systemTemp.createTemp('netpouch-history-wire-'),
    );
    final source = await File('${h.directory.path}/来源.bin')
        .writeAsBytes(List.generate(size, (i) => i & 255));
    h.shared = SharedFilesRepository();
    await h.shared.addAll([
      SharedFile(
        name: '来源.bin',
        path: source.path,
        referenceKey: source.path,
        sizeBytes: size,
      ),
    ]);
    h.identity = TerminalIdentityRepository(
      identity: const TerminalIdentity(terminalId: terminalId, name: '提供方'),
    );
    h.sender = TransferHistoryRepository(
      store:
          senderStore ??
          TransferHistoryJsonStore(File('${h.directory.path}/sender.json')),
      localTerminalId: terminalId,
    );
    h.receiver = TransferHistoryRepository(
      store: receiverStore ?? h.receiveStore,
      localTerminalId: clientId,
    );
    await h.sender.restore();
    await h.receiver.restore();
    h.runtime = AppRuntime(
      terminalRepository: h.identity,
      platform: PeerPlatform.windows,
      sharedFilesRepository: h.shared,
      history: h.sender,
    );
    final address = await h.runtime.start();
    await h.runtime.sharedSources!.refresh();
    h.peer = provider(address);
    h.file = (await SharedCatalogClient().fetch(
      address,
      expectedTerminalId: terminalId,
    )).files.single;
    await h.openService();
    return h;
  }

  Future<void> openService() async {
    service = FileDownloadService(
      targets: LocalDownloadTargetFactory(),
      checkpoints: checkpoints,
      history: receiver,
    );
    await service.restore();
  }

  Future<void> close() async {
    await service.close();
    await runtime.close();
    await receiver.close();
    await sender.close();
    await shared.close();
    await identity.close();
    await directory.delete(recursive: true);
  }
}

void main() {
  test('覆盖的内部接收副本不是额外文件成功，重启补登记不重复记录最终保存', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-history-update-',
    );
    final store = TransferHistoryJsonStore(
      File('${directory.path}/history.json'),
    );
    var history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final h = await UpdateHarness.start(history: history);
    try {
      h.subscriptionStore.fail = true;
      expect(await overwrite(h), false);
      expect(
        history.records
            .where(
              (r) =>
                  r.activity == TransferActivity.stage &&
                  r.result == TransferResult.saved,
            )
            .length,
        1,
      );
      expect(history.records.where((r) => r.isFileSaved).length, 1);
      final task = h.model.updateTask(h.subscription)!;
      expect(history.records.map((r) => r.taskId).toSet(), {task.taskId});
      await h.model.close();
      await history.close();
      history = TransferHistoryRepository(
        store: store,
        localTerminalId: clientId,
      );
      await history.restore();
      h.history = history;
      await h.restart();
      await h.server.close();
      expect(await h.model.saveUpdateAs(h.subscription), true);
      expect(history.records.where((r) => r.isFileSaved).length, 1);
      expect(
        history.records
            .where((r) => r.activity == TransferActivity.request)
            .length,
        1,
      );
      expect(await h.oldFile.readAsString(), 'abc');
    } finally {
      await h.close();
      await directory.delete(recursive: true);
    }
  });

  test('提供方记录版本拒绝与无效区段，不把 HTTP 拒绝误记为已发送', () async {
    final h = await HistoryWireHarness.start(size: 3);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      Future<void> request(String range, String version, int status) async {
        final address = h.peer.addresses.first;
        final req = await client.getUrl(
          Uri(
            scheme: 'http',
            host: address.host,
            port: address.port,
            path: '/v1/shares/${h.file.shareId}/content',
          ),
        );
        req.headers.set(FileTransferProtocol.terminalHeader, terminalId);
        req.headers.set(FileTransferProtocol.versionHeader, version);
        req.headers.set(
          HttpHeaders.ifMatchHeader,
          FileTransferProtocol.etag(h.file.contentSha256!),
        );
        req.headers.set(HttpHeaders.rangeHeader, range);
        final response = await req.close();
        expect(response.statusCode, status);
        await response.drain<void>();
      }

      await request('bytes=99-', h.file.version, 416);
      await request('bytes=0-', historyTaskId, 412);
      await h.runtime.close();
      await h.sender.flush();
      expect(h.sender.records.map((r) => r.result), [
        TransferResult.rejected,
        TransferResult.rejected,
      ]);
      expect(h.sender.records.map((r) => r.httpStatus), [416, 412]);
      expect(h.sender.records.last.requestedVersion, historyTaskId);
      expect(h.sender.records.last.version, h.file.version);
      expect(
        h.sender.records.every((r) => r.observedBytes == 0 && !r.isFileSaved),
        true,
      );
    } finally {
      client.close(force: true);
      await h.close();
    }
  });

  test('取消接收与撤销任务保留各自结果，整文件尚未保存就不能记为成功', () async {
    final h = await HistoryWireHarness.start(size: 3);
    try {
      final token = TransferCancellation();
      await expectLater(
        h.service.download(
          h.peer,
          h.file,
          destination: h.destination,
          cancellation: token,
          onProgress: (received, _) {
            if (received > 0) token.cancel();
          },
        ),
        throwsA(isA<DownloadException>()),
      );
      final attempt = h.receiver.records.singleWhere(
        (r) => r.activity == TransferActivity.request,
      );
      await h.service.discard(terminalId, h.file.shareId, h.file.version);
      final cancelled = h.receiver.records.singleWhere(
        (r) => r.activity == TransferActivity.cancel,
      );
      expect(attempt.result, TransferResult.cancelled);
      expect(cancelled.taskId, attempt.taskId);
      expect(cancelled.observedBytes, 0);
      expect(h.receiver.records.where((r) => r.isFileSaved), isEmpty);
      expect(await File(h.destination).exists(), false);
    } finally {
      await h.close();
    }
  });
  test('两侧真实请求共享任务及尝试标识，各自记录字节；提供方不声称对方已保存', () async {
    final h = await HistoryWireHarness.start(size: 3);
    try {
      await h.service.download(h.peer, h.file, destination: h.destination);
      await h.runtime.close();
      await h.sender.flush();
      await h.receiver.flush();
      final received = h.receiver.records.singleWhere(
        (r) => r.activity == TransferActivity.request,
      );
      final sent = h.sender.records.single;
      expect(sent.requesterId, clientId);
      expect(sent.providerId, terminalId);
      expect(sent.taskId, received.taskId);
      expect(sent.attemptId, received.attemptId);
      expect(sent.id, isNot(received.id));
      expect(sent.result, TransferResult.sent);
      expect(sent.observedBytes, 3);
      expect(received.observedBytes, 3);
      expect(received.result, TransferResult.received);
      expect(h.sender.records.where((r) => r.isFileSaved), isEmpty);
      expect(h.receiver.records.where((r) => r.isFileSaved).length, 1);
      expect(sent.localPath, isNull);
      expect(await File(h.destination).readAsBytes(), [0, 1, 2]);
    } finally {
      await h.close();
    }
  });

  test('暂停后重新创建接收端仍关联原任务，续传只统计新响应字节，区段不冒充整文件成功', () async {
    final h = await HistoryWireHarness.start();
    try {
      final token = TransferCancellation();
      await expectLater(
        h.service.download(
          h.peer,
          h.file,
          destination: h.destination,
          cancellation: token,
          onProgress: (received, _) {
            if (received > 0) token.pause();
          },
        ),
        throwsA(isA<DownloadException>()),
      );
      final checkpoint = (await h.checkpoints.load()).single;
      final taskId = checkpoint.taskId;
      expect(taskId, isNotNull);
      final offset = checkpoint.received;
      expect(offset, inInclusiveRange(1, h.file.sizeBytes - 1));
      await h.service.close();
      await h.receiver.close();
      h.receiver = TransferHistoryRepository(
        store: h.receiveStore,
        localTerminalId: clientId,
      );
      await h.receiver.restore();
      await h.openService();
      await h.service.download(
        h.peer,
        h.file,
        destination: h.destination,
        resume: true,
      );
      await h.runtime.close();
      await h.sender.flush();
      await h.receiver.flush();
      final attempts = h.receiver.records
          .where((r) => r.activity == TransferActivity.request)
          .toList();
      expect(attempts.length, 2);
      expect(attempts.map((r) => r.taskId).toSet(), {taskId});
      expect(attempts.map((r) => r.attemptId).toSet().length, 2);
      expect(attempts.first.result, TransferResult.paused);
      expect(attempts.last.rangeStart, offset);
      expect(attempts.last.rangeEnd, h.file.sizeBytes - 1);
      expect(attempts.last.observedBytes, h.file.sizeBytes - offset);
      expect(h.receiver.records.where((r) => r.isFileSaved).length, 1);
      expect(h.sender.records.every((r) => r.taskId == taskId), true);
      expect(h.sender.records.last.rangeStart, offset);
      expect(h.sender.records.last.isFileSaved, false);
    } finally {
      await h.close();
    }
  });

  test('历史写入阻塞或失败不阻塞文件接收与保存，历史修复后可补写', () async {
    final sendStore = MemoryHistoryStore()..gate = Completer<void>();
    final receiveStore = MemoryHistoryStore()..failSave = true;
    final h = await HistoryWireHarness.start(
      size: 3,
      senderStore: sendStore,
      receiverStore: receiveStore,
    );
    try {
      final receipt = await h.service
          .download(h.peer, h.file, destination: h.destination)
          .timeout(const Duration(seconds: 10));
      expect(receipt.sizeBytes, 3);
      expect(sendStore.gate!.isCompleted, false);
      expect(await File(h.destination).readAsBytes(), [0, 1, 2]);
      await h.receiver.flush();
      expect(h.receiver.warning, contains('保存失败'));
      expect(h.receiver.records.where((r) => r.isFileSaved).length, 1);
      receiveStore.failSave = false;
      await h.receiver.flush();
      expect(receiveStore.saved.where((r) => r.isFileSaved).length, 1);
    } finally {
      if (!sendStore.gate!.isCompleted) sendStore.gate!.complete();
      await h.close();
    }
  });

  test('旧端或无效自报身份按未知记录，重复自报尝试也不会覆盖已有历史', () async {
    final h = await HistoryWireHarness.start(size: 3);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      Future<void> request() async {
        final address = h.peer.addresses.first;
        final request = await client.getUrl(
          Uri(
            scheme: 'http',
            host: address.host,
            port: address.port,
            path: '/v1/shares/${h.file.shareId}/content',
          ),
        );
        request.headers.set(FileTransferProtocol.terminalHeader, terminalId);
        request.headers.set(FileTransferProtocol.versionHeader, h.file.version);
        request.headers.set(
          HttpHeaders.ifMatchHeader,
          FileTransferProtocol.etag(h.file.contentSha256!),
        );
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=1-2');
        request.headers.set(FileTransferProtocol.requesterHeader, clientId);
        request.headers.set(FileTransferProtocol.taskHeader, historyTaskId);
        request.headers.set(FileTransferProtocol.attemptHeader, version);
        final response = await request.close();
        expect(response.statusCode, 206);
        await response.drain<void>();
      }

      // HTTP 头只允许兼容的字节，使用合法 ASCII 的无效 UUID 模拟旧端未提供可信关联。
      final address = h.peer.addresses.first;
      final old = await client.getUrl(
        Uri(
          scheme: 'http',
          host: address.host,
          port: address.port,
          path: '/v1/shares/${h.file.shareId}/content',
        ),
      );
      old.headers.set(FileTransferProtocol.terminalHeader, terminalId);
      old.headers.set(FileTransferProtocol.versionHeader, h.file.version);
      old.headers.set(
        HttpHeaders.ifMatchHeader,
        FileTransferProtocol.etag(h.file.contentSha256!),
      );
      old.headers.set(FileTransferProtocol.taskHeader, 'invalid');
      old.headers.set(FileTransferProtocol.requesterHeader, 'invalid');
      old.headers.set(FileTransferProtocol.attemptHeader, 'invalid');
      final response = await old.close();
      await response.drain<void>();
      await request();
      await request();
      await h.runtime.close();
      await h.sender.flush();
      expect(h.sender.records.length, 3);
      expect(h.sender.records.first.requesterId, isNull);
      expect(h.sender.records.first.attemptId, isNull);
      final reported = h.sender.records.skip(1).toList();
      expect(reported.map((r) => r.taskId).toSet(), {historyTaskId});
      expect(reported.map((r) => r.attemptId).toSet(), {version});
      expect(reported.map((r) => r.id).toSet().length, 2);
      expect(reported.every((r) => r.localPath == null), true);
    } finally {
      client.close(force: true);
      await h.close();
    }
  });

  test('接收端自动重试即使没有已保留前缀也沿用任务，每次内容请求有独立尝试', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-history-retry-',
    );
    final server = await ContentServer.start();
    final history = TransferHistoryRepository(
      store: TransferHistoryJsonStore(File('${directory.path}/history.json')),
      localTerminalId: clientId,
    );
    await history.restore();
    final service = FileDownloadService(
      targets: LocalDownloadTargetFactory(),
      history: history,
    );
    final model = DownloadsViewModel(
      service: service,
      picker: PickerStub()..selected = '${directory.path}/接收.txt',
      retryBaseDelay: Duration.zero,
    );
    final tasks = <String?>[], attempts = <String?>[];
    server.onContent = (request) async {
      tasks.add(request.headers.value(FileTransferProtocol.taskHeader));
      attempts.add(request.headers.value(FileTransferProtocol.attemptHeader));
      if (tasks.length == 1) {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      server.headers(request.response);
      request.response.add([97, 98, 99]);
      await request.response.close();
    };
    try {
      await model.download(savedSubscription(), provider(server.address));
      expect(model.state(savedSubscription())!.phase, DownloadPhase.completed);
      expect(tasks.length, 2);
      expect(tasks.toSet().length, 1);
      expect(attempts.toSet().length, 2);
      final records = history.records
          .where((r) => r.activity == TransferActivity.request)
          .toList();
      expect(records.first.result, TransferResult.failed);
      expect(records.first.observedBytes, 0);
      expect(records.last.observedBytes, 3);
      expect(history.records.where((r) => r.isFileSaved).length, 1);
    } finally {
      await model.close();
      await history.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });

  test('数据接收成功但提交失败分开记录，离线重试保存没有重复网络字节', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-history-save-',
    );
    final server = await ContentServer.start();
    final history = TransferHistoryRepository(
      store: TransferHistoryJsonStore(File('${directory.path}/history.json')),
      localTerminalId: clientId,
    );
    await history.restore();
    final service = FileDownloadService(
      targets: LocalDownloadTargetFactory(),
      history: history,
    );
    final destination = '${directory.path}/冲突.txt';
    server.onContent = (request) async {
      await File(destination).writeAsString('外部文件');
      server.headers(request.response);
      request.response.add([97, 98, 99]);
      await request.response.close();
    };
    try {
      await expectLater(
        service.download(
          provider(server.address),
          advertised(),
          destination: destination,
        ),
        throwsA(isA<DownloadException>()),
      );
      final request = history.records.singleWhere(
        (r) => r.activity == TransferActivity.request,
      );
      expect(request.result, TransferResult.received);
      expect(request.failure, isNull);
      expect(
        history.records
            .singleWhere((r) => r.activity == TransferActivity.save)
            .result,
        TransferResult.failed,
      );
      await server.close();
      await service.saveCompleted(
        terminalId,
        shareId,
        version,
        destination: '${directory.path}/另存.txt',
      );
      final saved = history.records.singleWhere((r) => r.isFileSaved);
      expect(saved.taskId, request.taskId);
      expect(saved.observedBytes, 0);
      expect(server.contentRequests, 1);
      expect(await File(destination).readAsString(), '外部文件');
    } finally {
      await service.close();
      await history.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });
}
