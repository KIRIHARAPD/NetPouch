import 'dart:async';
import 'dart:convert';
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
    show ContentServer, advertised, provider, terminalId, shareId, version;

/// 在内容请求后制造真实目标冲突，确保失败发生在校验后的提交阶段。
class SaveHarness {
  SaveHarness(this.directory, this.server, this.store);
  final Directory directory;
  final ContentServer server;
  final DownloadCheckpointsJsonStore store;
  late FileDownloadService service;
  String get destination => '${directory.path}/目标.txt';
  PausedDownload? get partial => service.paused(terminalId, shareId, version);
  File get temporary => directory
      .listSync(recursive: true)
      .whereType<File>()
      .singleWhere((f) => f.path.endsWith('content.part'));
  static Future<SaveHarness> start() async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-save-retry-',
    );
    final h = SaveHarness(
      directory,
      await ContentServer.start(),
      DownloadCheckpointsJsonStore(
        File('${directory.path}/data/downloads.json'),
      ),
    );
    h.service = h.createService();
    await h.service.restore();
    h.server.onContent = (request) async {
      await File(h.destination).writeAsString('其他程序的文件');
      h.server.headers(request.response);
      request.response.add([97, 98, 99]);
      await request.response.close();
    };
    return h;
  }

  FileDownloadService createService({DownloadCheckpointsStore? checkpoints}) =>
      FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        checkpoints: checkpoints ?? store,
      );
  Future<void> failSaving() => expectLater(
    service.download(
      provider(server.address),
      advertised(),
      destination: destination,
    ),
    throwsA(isA<DownloadException>()),
  );
  Future<DownloadReceipt> save({
    String? destination,
    TransferCancellation? token,
  }) => service.saveCompleted(
    terminalId,
    shareId,
    version,
    destination: destination,
    cancellation: token,
  );
  Future<void> restart({DownloadCheckpointsStore? checkpoints}) async {
    await service.close();
    service = createService(checkpoints: checkpoints);
    await service.restore();
  }

  Future<void> close() async {
    await service.close();
    await server.close();
    await directory.delete(recursive: true);
  }
}

class FailNewLocation implements DownloadCheckpointsStore {
  FailNewLocation(this.native, this.original);
  final DownloadCheckpointsStore native;
  final String original;
  @override
  Future<List<DownloadCheckpoint>> load() => native.load();
  @override
  Future<void> save(List<DownloadCheckpoint> records) async {
    if (records.any((r) => r.destination != original)) {
      throw const FileSystemException('模拟新位置记录保存失败');
    }
    await native.save(records);
  }
}

/// 在记录成功保存后触发竞态，验证新引用已发布时的取消和提交冲突。
class AfterSaveStore implements DownloadCheckpointsStore {
  AfterSaveStore(this.native, this.afterSave);
  final DownloadCheckpointsStore native;
  final Future<void> Function(List<DownloadCheckpoint>) afterSave;
  @override
  Future<List<DownloadCheckpoint>> load() => native.load();
  @override
  Future<void> save(List<DownloadCheckpoint> records) async {
    await native.save(records);
    await afterSave(records);
  }
}

FileSubscription savedSubscription() => FileSubscription(
  sourceTerminalId: terminalId,
  sourceName: '提供方',
  sourcePlatform: PeerPlatform.windows,
  file: advertised(),
  createdAt: DateTime.utc(2026),
);

void main() {
  test('另存记录发布后遇到提交冲突，重启从新位置恢复且保留两侧已有目标', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      final oldPart = h.temporary;
      final path = '${h.directory.path}/新冲突.txt';
      await h.restart(
        checkpoints: AfterSaveStore(h.store, (records) async {
          if (records.any((r) => r.destination == path) &&
              !await File(path).exists()) {
            await File(path).writeAsString('新位置的其他文件');
          }
        }),
      );
      await expectLater(
        h.save(destination: path),
        throwsA(isA<DownloadException>()),
      );
      expect(h.partial!.destination, path);
      expect(await oldPart.exists(), false);
      expect((await h.store.load()).single.destination, path);
      await h.restart();
      await h.server.close();
      final finalPath = '${h.directory.path}/最终.txt';
      await h.save(destination: finalPath);
      expect(await File(finalPath).readAsString(), 'abc');
      expect(await File(path).readAsString(), '新位置的其他文件');
      expect(await File(h.destination).readAsString(), '其他程序的文件');
    } finally {
      await h.close();
    }
  });

  test('另存记录发布时取消，清理新旧临时内容但不产生最终文件', () async {
    final h = await SaveHarness.start();
    final token = TransferCancellation();
    try {
      await h.failSaving();
      final oldPart = h.temporary;
      final path = '${h.directory.path}/取消另存.txt';
      await h.restart(
        checkpoints: AfterSaveStore(h.store, (records) async {
          if (records.any((r) => r.destination == path)) token.cancel();
        }),
      );
      await expectLater(
        h.save(destination: path, token: token),
        throwsA(isA<DownloadException>()),
      );
      expect(await File(path).exists(), false);
      expect(await oldPart.exists(), false);
      expect(h.partial, isNull);
      expect(await h.store.load(), isEmpty);
      expect(
        h.directory
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('content.part')),
        isEmpty,
      );
    } finally {
      await h.close();
    }
  });

  test('提交冲突保留已校验内容，来源关闭后可本地重试且不重传', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      expect(h.partial!.readyToSave, true);
      expect((await h.store.load()).single.readyToSave, true);
      expect(await h.temporary.readAsString(), 'abc');
      expect(await File(h.destination).readAsString(), '其他程序的文件');
      await h.server.close();
      await File(h.destination).delete();
      await h.save();
      expect(await File(h.destination).readAsString(), 'abc');
      expect(h.server.contentRequests, 1);
      expect(await h.store.load(), isEmpty);
    } finally {
      await h.close();
    }
  });

  test('另存到不同目录使用本地复制，保留原有目标并清理旧临时文件', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      final oldPart = h.temporary;
      final folder = await Directory('${h.directory.path}/新目录').create();
      final path = '${folder.path}/另存.txt';
      await h.server.close();
      final receipt = await h.save(destination: path);
      expect(receipt.path, path);
      expect(await File(path).readAsString(), 'abc');
      expect(await File(h.destination).readAsString(), '其他程序的文件');
      expect(await oldPart.exists(), false);
      expect(await h.store.load(), isEmpty);
    } finally {
      await h.close();
    }
  });

  test('另存目标已存在时不覆盖，不改变旧检查点和原临时内容', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      final old = (await h.store.load()).single.toJson();
      final path = '${h.directory.path}/已有.txt';
      await File(path).writeAsString('已有内容');
      await expectLater(
        h.save(destination: path),
        throwsA(isA<DownloadException>()),
      );
      expect(await File(path).readAsString(), '已有内容');
      expect((await h.store.load()).single.toJson(), old);
      expect(await h.temporary.readAsString(), 'abc');
    } finally {
      await h.close();
    }
  });

  test('新位置检查点保存失败仍保留旧断点，清理未发布的新临时副本', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      final old = (await h.store.load()).single.toJson();
      await h.restart(checkpoints: FailNewLocation(h.store, h.destination));
      await expectLater(
        h.save(destination: '${h.directory.path}/另存.txt'),
        throwsA(isA<DownloadException>()),
      );
      expect((await h.store.load()).single.toJson(), old);
      expect(h.partial!.destination, h.destination);
      expect(await h.temporary.readAsString(), 'abc');
    } finally {
      await h.close();
    }
  });

  test('保存失败后重启恢复待保存状态，不需要来源在线或重新确认清单', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      await h.restart();
      expect(h.partial!.readyToSave, true);
      await h.server.close();
      await h.save(destination: '${h.directory.path}/恢复另存.txt');
      expect(await File('${h.directory.path}/恢复另存.txt').readAsString(), 'abc');
      expect(h.server.contentRequests, 1);
    } finally {
      await h.close();
    }
  });

  test('旧版完整偏移不自动标记为已校验，不允许直接离线保存', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      await h.service.close();
      final document =
          jsonDecode(await h.store.file.readAsString()) as Map<String, dynamic>;
      document['version'] = 2;
      for (final entry in document['downloads'] as List) {
        (entry as Map).remove('readyToSave');
      }
      await h.store.file.writeAsString(jsonEncode(document));
      await h.restart();
      expect(h.partial!.readyToSave, false);
      await expectLater(h.save(), throwsA(isA<DownloadException>()));
    } finally {
      await h.close();
    }
  });

  test('待保存内容被同长度篡改时再次校验并拒绝提交', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      await h.temporary.writeAsString('abd');
      await expectLater(
        h.save(destination: '${h.directory.path}/不应创建.txt'),
        throwsA(isA<DownloadException>()),
      );
      expect(await File('${h.directory.path}/不应创建.txt').exists(), false);
      expect(await File(h.destination).readAsString(), '其他程序的文件');
    } finally {
      await h.close();
    }
  });

  test('取消待保存任务只清理临时内容和记录，保留已有目标', () async {
    final h = await SaveHarness.start();
    try {
      await h.failSaving();
      final part = h.temporary;
      await h.service.discard(terminalId, shareId, version);
      expect(await part.exists(), false);
      expect(await h.store.load(), isEmpty);
      expect(await File(h.destination).readAsString(), '其他程序的文件');
    } finally {
      await h.close();
    }
  });

  test('另存选择取消保留任务，重试保存不重复选择且可离线执行', () async {
    final h = await SaveHarness.start();
    final picker = PickerStub()..selected = h.destination;
    final model = DownloadsViewModel(service: h.service, picker: picker);
    try {
      final saved = savedSubscription();
      await model.download(saved, provider(h.server.address));
      expect(model.state(saved)!.phase, DownloadPhase.awaitingSave);
      picker.selected = null;
      await model.save(saved, chooseLocation: true);
      expect(model.state(saved)!.phase, DownloadPhase.awaitingSave);
      expect(h.partial!.readyToSave, true);
      await File(h.destination).delete();
      await h.server.close();
      await model.save(saved);
      expect(picker.calls, 2);
      expect(model.state(saved)!.phase, DownloadPhase.completed);
      expect(await File(h.destination).readAsString(), 'abc');
    } finally {
      await model.close();
      await h.close();
    }
  });

  test('另存选择期间关闭模型，迟到的路径不能提交本地内容', () async {
    final h = await SaveHarness.start();
    final gate = Completer<String?>();
    final model = DownloadsViewModel(
      service: h.service,
      picker: PickerStub()..onChoose = () => gate.future,
    );
    try {
      await h.failSaving();
      final pending = model.save(savedSubscription(), chooseLocation: true);
      await model.close();
      final path = '${h.directory.path}/迟到.txt';
      gate.complete(path);
      await pending;
      expect(await File(path).exists(), false);
      expect((await h.store.load()).single.readyToSave, true);
    } finally {
      await model.close();
      await h.close();
    }
  });
}
