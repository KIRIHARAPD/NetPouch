import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/ports/download_disk_space.dart';
import 'package:netpouch/core/ports/download_target.dart';
import 'package:netpouch/core/transfer/download_checkpoint.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/download_storage_error.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/platform/windows_download_storage.dart';
import 'package:netpouch/storage/download_checkpoints_json_store.dart';

import '../../platform/download_storage_test.dart' show FakeDiskSpace;
import 'file_download_test.dart'
    show ContentServer, provider, advertised, terminalId, shareId, version;
import 'save_completed_test.dart' show SaveHarness;

import 'package:netpouch/features/workspace/downloads_view_model.dart';

import '../../features/workspace/download_queue_test.dart' show QueuedService;
import '../../features/workspace/downloads_view_model_test.dart'
    show PickerStub;
import '../../features/workspace/terminal_selection_test.dart'
    show peer, peerId;
import '../subscriptions/subscriptions_repository_test.dart' show subscription;

/// 保持真实文件和检查点，只在第二次写入后注入部分写入失败。
class FaultyTargets
    implements PersistentDownloadTargetFactory, DownloadCapacityGuard {
  FaultyTargets(this.space)
    : native = LocalDownloadTargetFactory(diskSpace: space, reserveBytes: 0);
  final FakeDiskSpace space;
  final LocalDownloadTargetFactory native;
  final requirements = <int>[];
  int? failCode;
  bool failFlush = false;
  bool restoreUnavailable = false;
  Completer<void>? restoreStarted;
  Completer<void>? restoreRelease;
  int writes = 0;
  @override
  Future<void> ensureCapacity(String destination, int additionalBytes) async {
    requirements.add(additionalBytes);
    await native.ensureCapacity(destination, additionalBytes);
  }

  @override
  Future<DownloadTarget> create(String destination) async => FaultyTarget(
    await native.create(destination) as PersistentDownloadTarget,
    this,
  );
  @override
  Future<PersistentDownloadTarget?> restore(
    DownloadCheckpoint checkpoint,
  ) async {
    if (restoreStarted != null && !restoreStarted!.isCompleted) {
      restoreStarted!.complete();
    }
    await restoreRelease?.future;
    if (restoreUnavailable) {
      throw windowsDownloadError(3, DownloadStorageStage.read);
    }
    final target = await native.restore(checkpoint);
    return target == null ? null : FaultyTarget(target, this);
  }
}

class FaultyTarget implements PersistentDownloadTarget {
  FaultyTarget(this.native, this.owner);
  final PersistentDownloadTarget native;
  final FaultyTargets owner;
  @override
  String get temporaryId => native.temporaryId;
  @override
  String get parentPath => native.parentPath;
  @override
  Future<void> write(List<int> bytes) async {
    owner.writes++;
    if (owner.failCode != null && owner.writes == 2) {
      await native.write(bytes.take(1).toList());
      if (owner.failCode == 3) owner.restoreUnavailable = true;
      throw windowsDownloadError(owner.failCode!, DownloadStorageStage.write);
    }
    await native.write(bytes);
  }

  @override
  Future<void> flush() async {
    if (owner.failFlush && owner.writes > 0) {
      owner.failFlush = false;
      throw windowsDownloadError(112, DownloadStorageStage.write);
    }
    await native.flush();
  }

  @override
  Future<void> suspend() => native.suspend();
  @override
  Future<int> length() => native.length();
  @override
  Stream<List<int>> readPartial() => native.readPartial();
  @override
  Future<void> reopen(int length) => native.reopen(length);
  @override
  Future<void> commit({required void Function() checkCancelled}) =>
      native.commit(checkCancelled: checkCancelled);
  @override
  Future<void> abort() => native.abort();
}

void main() {
  test('来源停止共享、忙碌、身份不符及区段失效分别显示中文原因', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-source-errors-',
    );
    final server = await ContentServer.start();
    final service = FileDownloadService(
      targets: FaultyTargets(FakeDiskSpace(100)),
    );
    try {
      for (final entry in {
        404: '停止共享',
        503: '暂不可用',
        409: '身份不匹配',
        416: '区段',
      }.entries) {
        server.onContent = (request) async {
          request.response.statusCode = entry.key;
          await request.response.close();
        };
        await expectLater(
          service.download(
            provider(server.address),
            advertised(),
            destination: '${directory.path}/目标.txt',
          ),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              '中文原因',
              contains(entry.value),
            ),
          ),
        );
        expect(await File('${directory.path}/目标.txt').exists(), false);
      }
    } finally {
      await service.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });

  test('连接中断和超时提示网络原因，不引导用户检查磁盘权限', () async {
    for (final error in [
      const SocketException('模拟断网'),
      TimeoutException('模拟休眠后连接超时'),
    ]) {
      final service = QueuedService()
        ..onDownload = (_, _) async {
          throw error;
        };
      final model = DownloadsViewModel(
        service: service,
        picker: PickerStub(),
        maxNetworkRetries: 0,
      );
      final saved = subscription(source: peerId);
      await model.download(saved, peer());
      expect(model.state(saved)!.error, contains('网络'));
      expect(model.state(saved)!.error, isNot(contains('保存位置')));
      await model.close();
    }
  });
  test('存储错误展示具体中文原因，不进入网络自动重试', () async {
    for (final code in [112, 5, 32, 3]) {
      final service = QueuedService()
        ..onDownload = (_, _) async {
          throw windowsDownloadError(code, DownloadStorageStage.write);
        };
      final model = DownloadsViewModel(
        service: service,
        picker: PickerStub(),
        retryBaseDelay: Duration.zero,
      );
      final saved = subscription(source: peerId);
      await model.download(saved, peer());
      expect(service.requests, hasLength(1));
      expect(model.state(saved)!.phase, DownloadPhase.failed);
      expect(model.state(saved)!.error, startsWith('写入临时文件失败'));
      expect(model.state(saved)!.error, isNot(contains('网络')));
      await model.close();
    }
  });
  test('空间不足在创建目标和内容请求之前拒绝，不误报网络错误', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-low-space-',
    );
    final server = await ContentServer.start();
    final targets = FaultyTargets(FakeDiskSpace(2));
    final service = FileDownloadService(targets: targets);
    try {
      await expectLater(
        service.download(
          provider(server.address),
          advertised(),
          destination: '${directory.path}/目标.txt',
        ),
        throwsA(
          isA<DownloadStorageException>().having(
            (e) => e.issue,
            '容量错误',
            DownloadStorageIssue.diskFull,
          ),
        ),
      );
      expect(targets.requirements, [3]);
      expect(server.contentRequests, 0);
      expect(directory.listSync(), isEmpty);
    } finally {
      await service.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });

  for (final code in [112, 5, 32, 3]) {
    test('写入发生系统错误 $code 时回退到已确认前缀，恢复后只下载剩余字节', () async {
      final directory = await Directory.systemTemp.createTemp(
        'netpouch-write-failure-',
      );
      final server = await ContentServer.start();
      final space = FakeDiskSpace(3);
      final targets = FaultyTargets(space)..failCode = code;
      final store = DownloadCheckpointsJsonStore(
        File('${directory.path}/data/downloads.json'),
      );
      final service = FileDownloadService(
        targets: targets,
        checkpoints: store,
        checkpointBytes: 1,
      );
      final release = Completer<void>();
      final ranges = <String?>[];
      final path = '${directory.path}/目标.txt';
      server.onContent = (request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        server.headers(request.response);
        request.response.bufferOutput = false;
        try {
          if (range == null) {
            request.response.add([97]);
            await request.response.flush();
            await release.future;
          } else {
            request.response.statusCode = 206;
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 1-2/3',
            );
          }
          request.response.add([98, 99]);
          await request.response.close();
        } on IOException {
          /* 接收失败会主动断开。 */
        }
      };
      try {
        await service.restore();
        await expectLater(
          service.download(
            provider(server.address),
            advertised(),
            destination: path,
            onProgress: (received, _) {
              if (received == 1 && !release.isCompleted) release.complete();
            },
          ),
          throwsA(isA<DownloadStorageException>()),
        );
        expect((await store.load()).single.received, 1);
        expect(service.paused(terminalId, shareId, version)!.received, 1);
        final part = directory
            .listSync(recursive: true)
            .whereType<File>()
            .singleWhere((f) => f.path.endsWith('content.part'));
        expect(await part.readAsString(), code == 3 ? 'ab' : 'a');
        expect(await File(path).exists(), false);
        targets.restoreUnavailable = false;
        space.bytes = 2;
        await service.download(
          provider(server.address),
          advertised(),
          destination: path,
          resume: true,
        );
        expect(targets.requirements, [3, 2]);
        expect(ranges, [null, 'bytes=1-']);
        expect(await File(path).readAsString(), 'abc');
        expect(await store.load(), isEmpty);
      } finally {
        if (!release.isCompleted) release.complete();
        await service.close();
        await server.close();
        await directory.delete(recursive: true);
      }
    });
  }

  test('刷新失败不发布未确认偏移，保留零偏移记录与可重试目标', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-flush-failure-',
    );
    final server = await ContentServer.start();
    final targets = FaultyTargets(FakeDiskSpace(100))..failFlush = true;
    final store = DownloadCheckpointsJsonStore(
      File('${directory.path}/data/downloads.json'),
    );
    final service = FileDownloadService(
      targets: targets,
      checkpoints: store,
      checkpointBytes: 1,
    );
    try {
      await service.restore();
      await expectLater(
        service.download(
          provider(server.address),
          advertised(),
          destination: '${directory.path}/目标.txt',
        ),
        throwsA(isA<DownloadStorageException>()),
      );
      expect((await store.load()).single.received, 0);
      expect(service.paused(terminalId, shareId, version)!.received, 0);
      expect(service.paused(terminalId, shareId, version)!.readyToSave, false);
    } finally {
      await service.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });

  test('另存按完整副本检查空间，原位置重试只检查元数据空间且不丢待保存内容', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      await h.service.close();
      final space = FakeDiskSpace(2);
      final targets = FaultyTargets(space);
      h.service = FileDownloadService(targets: targets, checkpoints: h.store);
      await h.service.restore();
      await expectLater(
        h.save(destination: '${h.directory.path}/另存.txt'),
        throwsA(isA<DownloadStorageException>()),
      );
      expect(h.partial!.readyToSave, true);
      expect(await h.temporary.readAsString(), 'abc');
      await File(h.destination).delete();
      space.bytes = 0;
      await h.save();
      expect(targets.requirements, [3, 0]);
      expect(await File(h.destination).readAsString(), 'abc');
    } finally {
      await h.close();
    }
  });

  test('恢复旧前缀期间收到取消，不得把任务重新放回暂停列表', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-cancel-recovery-',
    );
    final server = await ContentServer.start();
    final targets = FaultyTargets(FakeDiskSpace(100))..failCode = 112;
    final started = Completer<void>();
    final recovering = Completer<void>();
    targets.restoreStarted = started;
    targets.restoreRelease = recovering;
    final store = DownloadCheckpointsJsonStore(
      File('${directory.path}/data/downloads.json'),
    );
    final service = FileDownloadService(
      targets: targets,
      checkpoints: store,
      checkpointBytes: 1,
    );
    final token = TransferCancellation();
    final release = Completer<void>();
    server.onContent = (request) async {
      server.headers(request.response);
      request.response.bufferOutput = false;
      try {
        request.response.add([97]);
        await request.response.flush();
        await release.future;
        request.response.add([98, 99]);
        await request.response.close();
      } on IOException {
        /* 接收取消会断开连接。 */
      }
    };
    try {
      await service.restore();
      final failure = expectLater(
        service.download(
          provider(server.address),
          advertised(),
          destination: '${directory.path}/目标.txt',
          cancellation: token,
          onProgress: (received, _) {
            if (received == 1 && !release.isCompleted) release.complete();
          },
        ),
        throwsA(
          isA<DownloadException>().having(
            (e) => e.message,
            '取消原因',
            contains('取消'),
          ),
        ),
      );
      await started.future;
      token.cancel();
      recovering.complete();
      await failure;
      expect(service.paused(terminalId, shareId, version), isNull);
      expect(await store.load(), isEmpty);
      expect(
        directory
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('content.part')),
        isEmpty,
      );
    } finally {
      if (!release.isCompleted) release.complete();
      if (!recovering.isCompleted) recovering.complete();
      await service.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });
}
