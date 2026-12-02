import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/local_copy.dart';
import 'package:netpouch/core/sharing/source_file_inspector.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/core/transfer/local_copies_repository.dart';
import 'package:netpouch/core/transfer/local_copy_inspector.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/platform/local_download_target.dart';

import '../../core/sharing/source_file_inspector_test.dart'
    show MemorySourceAccess;
import '../../core/transfer/local_copy_test.dart' show CopyStoreStub, receiptAt;
import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription;

void main() {
  test('本地检查最多并发两项，同副本合并，结束后可检查等待的文件', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-copy-model-',
    );
    final store = CopyStoreStub();
    final copies = LocalCopiesRepository(store);
    await copies.restore();
    final subscriptions = List.generate(
      3,
      (i) => subscription(id: '919108f7-52d1-4320-9bac-f847db4148a$i'),
    );
    for (var i = 0; i < subscriptions.length; i++) {
      final sub = subscriptions[i];
      final file = await File('${directory.path}/$i.txt').writeAsString('abc');
      await copies.record((
        sub.sourceTerminalId,
        sub.file.shareId,
        sub.file.version,
      ), receiptAt(file.path));
    }
    // 两个检查各自持有独立读取器，闸门阻塞读取以观察并发和重复请求。
    final gate = Completer<void>();
    final inspector = GateCopyInspector(gate);
    final model = DownloadsViewModel(
      service: FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        localCopies: copies,
      ),
      copyInspector: inspector,
    );
    try {
      final first = model.checkLocalCopy(subscriptions[0]);
      final second = model.checkLocalCopy(subscriptions[1]);
      await model.checkLocalCopy(subscriptions[0]);
      await model.checkLocalCopy(subscriptions[2]);
      expect(inspector.calls, 2);
      expect(model.localCopyStatus(subscriptions[0]), LocalCopyStatus.checking);
      expect(
        model.localCopyStatus(subscriptions[2]),
        LocalCopyStatus.unchecked,
      );
      gate.complete();
      await Future.wait([first, second]);
      expect(model.canCheckLocalCopy(subscriptions[2]), true);
      await model.checkLocalCopy(subscriptions[2]);
      expect(inspector.calls, 3);
      expect(
        model.localCopyStatus(subscriptions[2]),
        LocalCopyStatus.unchanged,
      );
    } finally {
      if (!gate.isCompleted) gate.complete();
      await model.close();
      await directory.delete(recursive: true);
    }
  });

  test('退出取消实际读取流程并等待句柄关闭，不发布迟到结果', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-copy-close-',
    );
    final file = await File('${directory.path}/文件.txt').writeAsString('abc');
    final sub = subscription();
    final copies = LocalCopiesRepository(CopyStoreStub());
    await copies.restore();
    await copies.record((
      sub.sourceTerminalId,
      sub.file.shareId,
      sub.file.version,
    ), receiptAt(file.path));
    final entered = Completer<void>();
    final gate = Completer<void>();
    final access = MemorySourceAccess([97, 98, 99])
      ..onRead = () async {
        if (!entered.isCompleted) entered.complete();
        await gate.future;
      };
    final model = DownloadsViewModel(
      service: FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        localCopies: copies,
      ),
      copyInspector: LocalCopyInspector(SourceFileInspector(access: access)),
    );
    var notifications = 0;
    model.addListener(() => notifications++);
    try {
      final checking = model.checkLocalCopy(sub);
      await entered.future;
      final beforeClose = notifications;
      var closed = false;
      final closing = model.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, false);
      gate.complete();
      await Future.wait([checking, closing]);
      expect(access.closes, 1);
      expect(notifications, beforeClose);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await model.close();
      await directory.delete(recursive: true);
    }
  });
}

/// 只控制检查完成时机，文件摘要和取消清理由实际检查器用例单独覆盖。
class GateCopyInspector extends LocalCopyInspector {
  GateCopyInspector(this.gate)
    : super(SourceFileInspector(access: MemorySourceAccess([])));
  final Completer<void> gate;
  int calls = 0;
  @override
  Future<LocalCopyStatus> check(LocalCopy copy, token) async {
    calls++;
    await gate.future;
    return LocalCopyStatus.unchanged;
  }
}
