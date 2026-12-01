import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/transfer/checkpoint_digest.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/core/transfer/download_checkpoint.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/ports/download_target.dart';
import 'package:netpouch/core/ports/download_checkpoints_store.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/storage/download_checkpoints_json_store.dart';

import 'file_download_test.dart'
    show ContentServer, advertised, provider, terminalId, shareId, version;

/// 用真实磁盘记录读取次数，验证定期保存不反复扫描已下载前缀。
class CountingTargets implements PersistentDownloadTargetFactory {
  final native = LocalDownloadTargetFactory();
  CountingTarget? target;
  @override
  Future<DownloadTarget> create(String destination) async =>
      target = CountingTarget(
        await native.create(destination) as PersistentDownloadTarget,
      );
  @override
  Future<PersistentDownloadTarget?> restore(
    DownloadCheckpoint checkpoint,
  ) async {
    final restored = await native.restore(checkpoint);
    return restored == null ? null : CountingTarget(restored);
  }
}

class CountingTarget implements PersistentDownloadTarget {
  CountingTarget(this.native);
  final PersistentDownloadTarget native;
  int reads = 0;
  int flushes = 0;
  @override
  String get temporaryId => native.temporaryId;
  @override
  String get parentPath => native.parentPath;
  @override
  Future<void> flush() async {
    flushes++;
    await native.flush();
  }

  @override
  Stream<List<int>> readPartial() {
    reads++;
    return native.readPartial();
  }

  @override
  Future<void> write(List<int> bytes) => native.write(bytes);
  @override
  Future<int> length() => native.length();
  @override
  Future<void> reopen(int expectedLength) => native.reopen(expectedLength);
  @override
  Future<void> suspend() => native.suspend();
  @override
  Future<void> abort() => native.abort();
  @override
  Future<void> commit({required void Function() checkCancelled}) =>
      native.commit(checkCancelled: checkCancelled);
}

class ObservedStore implements DownloadCheckpointsStore {
  ObservedStore(this.native, this.targets);
  final DownloadCheckpointsJsonStore native;
  final CountingTargets targets;
  final offsets = <int>[];
  bool failProgress = false;
  @override
  Future<List<DownloadCheckpoint>> load() => native.load();
  @override
  Future<void> save(List<DownloadCheckpoint> records) async {
    if (records.isNotEmpty) {
      final record = records.single;
      expect(targets.target!.flushes, greaterThan(offsets.length));
      final file = File(
        '${record.parentPath}/.netpouch-${record.temporaryId}/content.part',
      );
      expect(await file.length(), record.received);
      if (failProgress && record.received > 0) {
        throw const FileSystemException('模拟周期检查点写入失败');
      }
      offsets.add(record.received);
    }
    await native.save(records);
  }
}

void main() {
  test('检查点摘要符合独立计算的空前缀与短块参考向量', () {
    final digest = CheckpointDigest();
    expect(
      digest.snapshot,
      '36369fff9cf91d56511353389422df12ffdfc48cec28cff3e91816fc4601c191',
    );
    digest.add(utf8.encode('abc'));
    expect(
      digest.snapshot,
      '71f1e98725dca684afeb40e78d91528f67715cc28228c229d4900f1b615018c5',
    );
  });

  for (final mode in ['字节阈值', '时间阈值', '保存失败']) {
    test('$mode检查点在刷新数据后保存，周期阶段不重读历史前缀', () async {
      final directory = await Directory.systemTemp.createTemp(
        'netpouch-periodic-',
      );
      final server = await ContentServer.start();
      final bytes = utf8.encode('abcde');
      final metadata = advertised(
        size: 5,
        digest: sha256.convert(bytes).toString(),
      );
      server.metadata = metadata;
      final targets = CountingTargets();
      final native = DownloadCheckpointsJsonStore(
        File('${directory.path}/downloads.json'),
      );
      final store = ObservedStore(native, targets)
        ..failProgress = mode == '保存失败';
      final service = FileDownloadService(
        targets: targets,
        checkpoints: store,
        checkpointBytes: mode == '时间阈值' ? 1000 : 2,
        checkpointInterval: mode == '时间阈值'
            ? const Duration(microseconds: 1)
            : const Duration(minutes: 1),
      );
      final release = Completer<void>();
      server.onContent = (request) async {
        request.response.bufferOutput = false;
        server.headers(request.response);
        try {
          request.response.add(bytes.sublist(0, 2));
          await request.response.flush();
          await release.future;
          request.response.add(bytes.sublist(2));
          await request.response.close();
        } on IOException {
          // 周期保存失败会中断响应，测试服务端仍需释放等待状态。
        }
      };
      try {
        await service.restore();
        final downloading = service.download(
          provider(server.address),
          metadata,
          destination: '${directory.path}/文件.bin',
          onProgress: (received, _) {
            if (received >= 2 && !release.isCompleted) release.complete();
          },
        );
        if (mode == '保存失败') {
          await expectLater(downloading, throwsA(isA<DownloadException>()));
          expect((await native.load()).single.received, 0);
          expect(service.paused(terminalId, shareId, version)!.received, 2);
          expect(targets.target!.reads, 0);
        } else {
          await downloading;
          expect(store.offsets, containsAllInOrder([0, 2, 5]));
          expect(targets.target!.reads, 1, reason: '仅完成提交前读取实际临时文件一次');
          expect(await File('${directory.path}/文件.bin').readAsBytes(), bytes);
        }
      } finally {
        if (!release.isCompleted) release.complete();
        await service.close();
        await server.close();
        await directory.delete(recursive: true);
      }
    });
  }

  test('检查点摘要与输入分块无关，跨块和反复快照不改变后续结果', () {
    final bytes = List.generate(
      2 * CheckpointDigest.blockSize + 13,
      (i) => i & 255,
    );
    final complete = CheckpointDigest()..add(bytes);
    final split = CheckpointDigest();
    for (var start = 0; start < bytes.length; start += 1237) {
      final end = start + 1237 < bytes.length ? start + 1237 : bytes.length;
      split.add(bytes.sublist(start, end));
      final prefix = CheckpointDigest()..add(bytes.sublist(0, end));
      expect(split.snapshot, prefix.snapshot);
      expect(split.snapshot, split.snapshot);
    }
    expect(split.snapshot, complete.snapshot);
    expect(complete.snapshot, isNot(sha256.convert(bytes).toString()));
  });

  for (final savedOffset in [0, 8]) {
    test('真实接收进程强制终止后从 $savedOffset 字节检查点恢复，丢弃未确认尾部', () async {
      final directory = await Directory.systemTemp.createTemp(
        'netpouch-kill-recovery-',
      );
      final server = await ContentServer.start();
      final bytes = utf8.encode('abcdefghijklmnop');
      final metadata = advertised(
        size: bytes.length,
        digest: sha256.convert(bytes).toString(),
      );
      server.metadata = metadata;
      final destination = '${directory.path}/接收.bin';
      final store = DownloadCheckpointsJsonStore(
        File('${directory.path}/downloads.json'),
      );
      final sendTail = Completer<void>();
      final finishResponse = Completer<void>();
      server.onContent = (request) async {
        final response = request.response;
        response.bufferOutput = false;
        server.headers(response);
        try {
          response.add(bytes.sublist(0, savedOffset == 0 ? 3 : 8));
          await response.flush();
          await sendTail.future;
          if (savedOffset > 0) {
            response.add(bytes.sublist(8, 10));
            await response.flush();
          }
          await finishResponse.future;
          await response.close();
        } on IOException {
          // 子进程终止会直接断开连接，不通过正常暂停或退出保存。
        }
      };
      Process? process;
      StreamIterator<String>? output;
      final next = FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        checkpoints: store,
      );
      try {
        // 直接启动 SDK 可执行文件，确保强制终止的是接收进程而不是外层 bat 启动器。
        final sdkCache = File(Platform.resolvedExecutable)
            .parent
            .parent
            .parent
            .parent;
        final dartExecutable = '${sdkCache.path}/dart-sdk/bin/dart.exe';
        process = await Process.start(dartExecutable, [
          'run',
          'test/fixtures/download_crash_worker.dart',
          server.address.host,
          server.address.port.toString(),
          destination,
          store.file.path,
          jsonEncode(metadata.toJson()),
          '8',
          terminalId,
        ], workingDirectory: Directory.current.path);
        final child = process;
        final errors = child.stderr.transform(utf8.decoder).join();
        final lines = StreamIterator(
          child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
        );
        output = lines;
        Future<void> waitFor(int count) async {
          while (await lines.moveNext().timeout(const Duration(seconds: 60))) {
            final message = jsonDecode(lines.current) as Map<String, dynamic>;
            if ((message['received'] as int) >= count) return;
          }
          fail('接收进程提前退出：${await errors}');
        }

        await waitFor(savedOffset == 0 ? 3 : 8);
        sendTail.complete();
        if (savedOffset > 0) await waitFor(10);
        expect((await store.load()).single.received, savedOffset);
        expect(child.kill(ProcessSignal.sigkill), true);
        expect(
          await child.exitCode.timeout(const Duration(seconds: 10)),
          isNot(0),
        );
        await errors;
        await next.restore();
        expect(
          next.paused(terminalId, shareId, version)!.received,
          savedOffset,
        );
        expect(
          next.paused(terminalId, shareId, version)!.recoveryError,
          isNull,
        );
        final part = directory
            .listSync(recursive: true)
            .whereType<File>()
            .singleWhere((f) => f.path.endsWith('content.part'));
        expect(await part.length(), savedOffset);
        final ranges = <String?>[];
        server.onContent = (request) async {
          ranges.add(request.headers.value(HttpHeaders.rangeHeader));
          server.headers(request.response);
          if (savedOffset > 0) {
            request.response.statusCode = 206;
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 8-15/16',
            );
          }
          request.response.add(bytes.sublist(savedOffset));
          await request.response.close();
        };
        finishResponse.complete();
        await next.download(
          provider(server.address),
          metadata,
          destination: destination,
          resume: true,
        );
        expect(ranges, [savedOffset == 0 ? null : 'bytes=8-']);
        expect(await File(destination).readAsBytes(), bytes);
        expect(await store.load(), isEmpty);
      } finally {
        process?.kill(ProcessSignal.sigkill);
        if (process != null) await process.exitCode;
        await output?.cancel();
        if (!sendTail.isCompleted) sendTail.complete();
        if (!finishResponse.isCompleted) finishResponse.complete();
        await next.close();
        await server.close();
        await directory.delete(recursive: true);
      }
    });
  }
}
