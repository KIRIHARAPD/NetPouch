import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/local_copy.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/core/transfer/local_copies_repository.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/storage/download_checkpoints_json_store.dart';
import 'package:netpouch/storage/local_copies_json_store.dart';

import 'file_download_test.dart'
    show
        ContentServer,
        advertised,
        provider,
        terminalId,
        shareId,
        version,
        abcDigest;
import 'local_copy_test.dart' show CopyStoreStub, receiptAt;
import 'save_completed_test.dart' show SaveHarness, savedSubscription;

void main() {
  test('同版本新路径基线保存失败，不把旧路径的检查结果用于新副本', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-copy-path-',
    );
    final server = await ContentServer.start();
    final store = CopyStoreStub();
    final copies = LocalCopiesRepository(store);
    await copies.restore();
    final old = await File('${directory.path}/旧副本.txt').writeAsString('abc');
    await copies.record((terminalId, shareId, version), receiptAt(old.path));
    store.failSave = true;
    final checkpoints = DownloadCheckpointsJsonStore(
      File('${directory.path}/data/downloads.json'),
    );
    final service = FileDownloadService(
      targets: LocalDownloadTargetFactory(),
      checkpoints: checkpoints,
      localCopies: copies,
    );
    await service.restore();
    final model = DownloadsViewModel(service: service);
    try {
      final path = '${directory.path}/新副本.txt';
      await service.download(
        provider(server.address),
        advertised(),
        destination: path,
      );
      expect(model.state(savedSubscription())!.path, path);
      expect(model.state(savedSubscription())!.error, contains('校验基线保存失败'));
      expect(model.localCopyStatus(savedSubscription()), isNull);
      expect(model.canCheckLocalCopy(savedSubscription()), false);
      expect(copies.latest(terminalId, shareId, version)!.path, old.path);
      expect(await File(path).readAsString(), 'abc');
      expect(await old.readAsString(), 'abc');
    } finally {
      await model.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });

  test('真实下载建立持久基线，重启后离线检测同长度修改与删除且保留原文件', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-copy-download-',
    );
    final server = await ContentServer.start();
    final store = LocalCopiesJsonStore(
      File('${directory.path}/data/copies.json'),
    );
    final checkpoints = DownloadCheckpointsJsonStore(
      File('${directory.path}/data/downloads.json'),
    );
    final copies = LocalCopiesRepository(store);
    await copies.restore();
    final service = FileDownloadService(
      targets: LocalDownloadTargetFactory(),
      checkpoints: checkpoints,
      localCopies: copies,
    );
    await service.restore();
    final path = '${directory.path}/已下载.txt';
    try {
      final receipt = await service.download(
        provider(server.address),
        advertised(),
        destination: path,
      );
      expect(receipt.sha256Hex, abcDigest);
      expect(copies.latest(terminalId, shareId, version)!.path, path);
      expect(await checkpoints.load(), isEmpty);
      await service.close();
      await server.close();
      final restored = LocalCopiesRepository(store);
      await restored.restore();
      final model = DownloadsViewModel(
        service: FileDownloadService(
          targets: LocalDownloadTargetFactory(),
          localCopies: restored,
        ),
      );
      try {
        final sub = savedSubscription();
        expect(model.state(sub)!.phase, DownloadPhase.completed);
        expect(model.localCopyStatus(sub), LocalCopyStatus.unchecked);
        await model.checkLocalCopy(sub);
        expect(model.localCopyStatus(sub), LocalCopyStatus.unchanged);
        final modified = await File(path).lastModified();
        await File(path).writeAsString('abd');
        await File(path).setLastModified(modified);
        await model.checkLocalCopy(sub);
        expect(model.localCopyStatus(sub), LocalCopyStatus.modified);
        expect(await File(path).readAsString(), 'abd');
        await File(path).delete();
        await model.checkLocalCopy(sub);
        expect(model.localCopyStatus(sub), LocalCopyStatus.missing);
        expect(await File(path).exists(), false);
        expect(server.contentRequests, 1);
      } finally {
        await model.close();
      }
    } finally {
      await service.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });

  test('提交后基线保存失败仍报告成功，保留完整断点并在重启补记后清理', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-copy-recovery-',
    );
    final server = await ContentServer.start();
    final store = CopyStoreStub()..failSave = true;
    final copies = LocalCopiesRepository(store);
    await copies.restore();
    final checkpoints = DownloadCheckpointsJsonStore(
      File('${directory.path}/data/downloads.json'),
    );
    var service = FileDownloadService(
      targets: LocalDownloadTargetFactory(),
      checkpoints: checkpoints,
      localCopies: copies,
    );
    final path = '${directory.path}/已下载.txt';
    try {
      await service.restore();
      final receipt = await service.download(
        provider(server.address),
        advertised(),
        destination: path,
      );
      expect(receipt.path, path);
      expect(service.persistenceWarning, contains('校验基线保存失败'));
      expect(service.recovered(terminalId, shareId, version), isNotNull);
      expect(copies.latest(terminalId, shareId, version), isNull);
      expect((await checkpoints.load()).single.readyToSave, true);
      expect(await File(path).readAsString(), 'abc');
      await service.close();
      // 第二次仍失败也保留完整记录，不把已提交文件降为待下载或删除它。
      service = FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        checkpoints: checkpoints,
        localCopies: copies,
      );
      await service.restore();
      expect((await checkpoints.load()).length, 1);
      expect(service.paused(terminalId, shareId, version), isNull);
      await service.close();
      store.failSave = false;
      service = FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        checkpoints: checkpoints,
        localCopies: copies,
      );
      await service.restore();
      expect(copies.latest(terminalId, shareId, version)!.sha256Hex, abcDigest);
      expect(await checkpoints.load(), isEmpty);
      expect(await File(path).readAsString(), 'abc');
      expect(server.contentRequests, 1);
    } finally {
      await service.close();
      await server.close();
      await directory.delete(recursive: true);
    }
  });

  test('离线另存完成后才为新路径建立基线，冲突的原文件保持不变', () async {
    final h = await SaveHarness.start();
    final copies = LocalCopiesRepository(CopyStoreStub());
    await copies.restore();
    await h.service.close();
    h.service = FileDownloadService(
      targets: LocalDownloadTargetFactory(),
      checkpoints: h.store,
      localCopies: copies,
    );
    await h.service.restore();
    try {
      await h.failSaving();
      expect(copies.latest(terminalId, shareId, version), isNull);
      await h.server.close();
      final path = '${h.directory.path}/另存.txt';
      await h.save(destination: path);
      expect(copies.latest(terminalId, shareId, version)!.path, path);
      expect(await File(h.destination).readAsString(), '其他程序的文件');
      expect(await File(path).readAsString(), 'abc');
      expect(await h.store.load(), isEmpty);
    } finally {
      await h.close();
    }
  });
}
