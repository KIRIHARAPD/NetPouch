import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/file_subscription.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/ports/download_checkpoints_store.dart';
import 'package:netpouch/core/transfer/download_checkpoint.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/storage/download_checkpoints_json_store.dart';

import '../../features/workspace/downloads_view_model_test.dart'
    show PickerStub;
import 'file_download_test.dart'
    show advertised, provider, terminalId, shareId, version;
import 'range_resume_test.dart' show ResumeHarness;

/// 模拟检查点介质故障，实际传输和临时文件仍使用真实实现。
class FailingCheckpoints implements DownloadCheckpointsStore {
  FailingCheckpoints(this.store);
  final DownloadCheckpointsStore store;
  bool failWrites = false;
  bool failProgressWrites = false;
  bool failRemoval = false;
  @override
  Future<List<DownloadCheckpoint>> load() => store.load();
  @override
  Future<void> save(List<DownloadCheckpoint> records) async {
    if (failWrites ||
        (failProgressWrites && records.any((r) => r.received > 0)) ||
        (failRemoval && records.isEmpty)) {
      throw const FileSystemException('模拟检查点写入失败');
    }
    await store.save(records);
  }
}

void main() {
  late Directory data;
  late DownloadCheckpointsJsonStore store;
  setUp(() async {
    data = await Directory.systemTemp.createTemp('netpouch-checkpoints-');
    store = DownloadCheckpointsJsonStore(File('${data.path}/downloads.json'));
  });
  tearDown(() => data.delete(recursive: true));

  FileDownloadService reopen({DownloadCheckpointsStore? backend}) =>
      FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        checkpoints: backend ?? store,
      );
  PausedDownload? paused(FileDownloadService service) =>
      service.paused(terminalId, shareId, version);
  FileSubscription saved() => FileSubscription(
    sourceTerminalId: terminalId,
    sourceName: '提供方',
    sourcePlatform: PeerPlatform.windows,
    file: advertised(),
    createdAt: DateTime.utc(2026),
  );

  test('暂停并退出后从磁盘恢复为暂停，不请求网络，点击继续沿用原保存位置', () async {
    final h = await ResumeHarness.start(checkpoints: store);
    final next = reopen();
    final picker = PickerStub()..selected = '不应使用的新位置';
    final model = DownloadsViewModel(service: next, picker: picker);
    try {
      await h.pause();
      await h.service.close();
      expect((await store.load()).single.received, 1);
      await next.restore();
      expect(h.ranges, [null]);
      expect(model.state(saved())!.phase, DownloadPhase.paused);
      expect(model.state(saved())!.received, 1);
      await model.download(saved(), provider(h.server.address));
      expect(picker.calls, 0);
      expect(model.state(saved())!.phase, DownloadPhase.completed);
      expect(await File(h.destination).readAsBytes(), [97, 98, 99]);
      expect(await store.load(), isEmpty);
    } finally {
      await model.close();
      await h.close();
    }
  });

  test('正常退出将正在接收的任务暂停并持久保存，重启仍可继续', () async {
    final h = await ResumeHarness.start(checkpoints: store);
    final received = Completer<void>();
    final next = reopen();
    final result = expectLater(
      h.service.download(
        provider(h.server.address),
        advertised(),
        destination: h.destination,
        onProgress: (count, _) {
          if (count == 1 && !received.isCompleted) received.complete();
        },
      ),
      throwsA(isA<DownloadException>()),
    );
    try {
      await received.future;
      await h.service.close();
      await result;
      h.release.complete();
      await next.restore();
      expect(paused(next)!.received, 1);
      await next.download(
        provider(h.server.address),
        advertised(),
        destination: h.destination,
        resume: true,
      );
      expect(await File(h.destination).readAsString(), 'abc');
    } finally {
      await next.close();
      await h.close();
    }
  });

  test('崩溃遗留的未确认尾部先核验前缀，再回退到持久偏移', () async {
    final h = await ResumeHarness.start(checkpoints: store);
    final next = reopen();
    try {
      await h.pause();
      await h.service.close();
      await h.partial.writeAsBytes([98, 100], mode: FileMode.append);
      await next.restore();
      expect(await h.partial.readAsBytes(), [97]);
      await next.download(
        provider(h.server.address),
        advertised(),
        destination: h.destination,
        resume: true,
      );
      expect(await File(h.destination).readAsString(), 'abc');
    } finally {
      await next.close();
      await h.close();
    }
  });

  for (final kind in ['前缀篡改', '文件缺失', '归属标记变化']) {
    test('恢复遇到$kind保留失败记录，取消只撤销记录且不删除未知文件', () async {
      final h = await ResumeHarness.start(checkpoints: store);
      final next = reopen();
      try {
        await h.pause();
        await h.service.close();
        final part = h.partial;
        if (kind == '前缀篡改') await part.writeAsBytes([100]);
        if (kind == '文件缺失') await part.delete();
        if (kind == '归属标记变化') {
          await File('${part.parent.path}/owner').writeAsString('其他文件');
        }
        await next.restore();
        expect(paused(next)!.recoveryError, isNotNull);
        expect(h.ranges, [null]);
        await next.discard(terminalId, shareId, version);
        expect(await store.load(), isEmpty);
        if (kind != '文件缺失') expect(await part.exists(), true);
      } finally {
        await next.close();
        await h.close();
      }
    });
  }

  test('前缀恢复失败不截断未确认尾部、不请求来源', () async {
    final h = await ResumeHarness.start(checkpoints: store);
    final next = reopen();
    try {
      await h.pause();
      await h.service.close();
      await h.partial.writeAsBytes([100, 101, 102]);
      await next.restore();
      expect(paused(next)!.recoveryError, isNotNull);
      expect(await h.partial.readAsBytes(), [100, 101, 102]);
      expect(h.ranges, [null]);
    } finally {
      await next.close();
      await h.close();
    }
  });

  test('暂停检查点保存失败保留运行内进度，并给出中文原因', () async {
    final backend = FailingCheckpoints(store)..failProgressWrites = true;
    final h = await ResumeHarness.start(checkpoints: backend);
    try {
      await h.pause();
      expect(h.checkpoint!.recoveryError, contains('保存失败'));
      expect(await h.partial.readAsBytes(), [97]);
      backend.failProgressWrites = false;
      await h.resume();
      expect(await File(h.destination).readAsString(), 'abc');
    } finally {
      await h.close();
    }
  });

  test('取消检查点保存失败时仍保留任务及临时文件，重试后清理', () async {
    final backend = FailingCheckpoints(store);
    final h = await ResumeHarness.start(checkpoints: backend);
    try {
      await h.pause();
      backend.failWrites = true;
      await expectLater(
        h.service.discard(terminalId, shareId, version),
        throwsA(isA<FileSystemException>()),
      );
      expect(h.checkpoint, isNotNull);
      expect(await h.partial.readAsBytes(), [97]);
      backend.failWrites = false;
      await h.service.discard(terminalId, shareId, version);
      expect(await store.load(), isEmpty);
      expect(h.directory.listSync(), isEmpty);
    } finally {
      await h.close();
    }
  });

  test('提交成功但删除检查点失败，重启核验目标后恢复完成且不覆盖文件', () async {
    final backend = FailingCheckpoints(store)..failRemoval = true;
    final h = await ResumeHarness.start(checkpoints: backend);
    final next = reopen();
    try {
      h.release.complete();
      await h.service.download(
        provider(h.server.address),
        advertised(),
        destination: h.destination,
      );
      expect(h.service.persistenceWarning, isNotNull);
      expect((await store.load()).single.received, 3);
      await h.service.close();
      await next.restore();
      expect(next.recovered(terminalId, shareId, version)!.path, h.destination);
      expect(paused(next), isNull);
      expect(await store.load(), isEmpty);
      expect(await File(h.destination).readAsString(), 'abc');
      expect(h.ranges, [null]);
    } finally {
      await next.close();
      await h.close();
    }
  });

  test('提交后的目标被改变，重启不误报完成、不修改目标', () async {
    final backend = FailingCheckpoints(store)..failRemoval = true;
    final h = await ResumeHarness.start(checkpoints: backend);
    final next = reopen();
    try {
      h.release.complete();
      await h.service.download(
        provider(h.server.address),
        advertised(),
        destination: h.destination,
      );
      await h.service.close();
      await File(h.destination).writeAsString('其他内容');
      await next.restore();
      expect(next.recovered(terminalId, shareId, version), isNull);
      expect(paused(next)!.recoveryError, isNotNull);
      await next.discard(terminalId, shareId, version);
      expect(await File(h.destination).readAsString(), '其他内容');
    } finally {
      await next.close();
      await h.close();
    }
  });
}
