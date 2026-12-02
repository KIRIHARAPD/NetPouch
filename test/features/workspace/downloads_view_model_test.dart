import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/platform/download_location_picker.dart';

import '../../core/transfer/file_download_test.dart' show MemoryTargetFactory;
import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription;
import 'terminal_selection_test.dart' show peer, peerId;

class PickerStub extends DownloadLocationPicker {
  Future<String?> Function()? onChoose;
  String? selected = '用户选择的路径';
  int calls = 0;
  @override
  Future<String?> choose(String suggestedName) async {
    calls++;
    return onChoose == null ? selected : await onChoose!();
  }
}

class DownloadStub extends FileDownloadService {
  DownloadStub() : super(targets: MemoryTargetFactory());
  int calls = 0;
  Future<void> Function(TransferCancellation)? onDownload;
  @override
  Future<DownloadReceipt> download(
    Peer peer,
    SharedFileMetadata expected, {
    required String destination,
    bool resume = false,
    TransferCancellation? cancellation,
    void Function(int received, int total)? onProgress,
    String? taskId,
    bool staging = false,
  }) async {
    calls++;
    onProgress?.call(1, 3);
    await onDownload?.call(cancellation!);
    cancellation?.check();
    return DownloadReceipt(path: destination, sizeBytes: 3, sha256Hex: '测试摘要');
  }
}

void main() {
  test('取消保存对话框不发起下载，成功后保存本次结果且不修改订阅登记', () async {
    final picker = PickerStub()..selected = null;
    final service = DownloadStub();
    final model = DownloadsViewModel(service: service, picker: picker);
    final saved = subscription(source: peerId);
    final originalVersion = saved.file.version;
    await model.download(saved, peer());
    expect(service.calls, 0);
    expect(model.state(saved), isNull);
    picker.selected = '用户选择的路径';
    await model.download(saved, peer());
    expect(model.state(saved)!.phase, DownloadPhase.completed);
    expect(model.state(saved)!.path, picker.selected);
    expect(model.state(saved)!.received, 3);
    expect(saved.file.version, originalVersion);
    await model.close();
  });

  test('重复点击不会另开保存窗口，用户中止后可从头重试', () async {
    final gate = Completer<void>();
    final service = DownloadStub()
      ..onDownload = (cancellation) async {
        final unregister = cancellation.listen(() {
          if (!gate.isCompleted) gate.complete();
        });
        try {
          await gate.future;
        } finally {
          unregister();
        }
      };
    final picker = PickerStub();
    final model = DownloadsViewModel(service: service, picker: picker);
    final saved = subscription(source: peerId);
    final first = model.download(saved, peer());
    await Future<void>.delayed(Duration.zero);
    await model.download(saved, peer());
    expect(picker.calls, 1);
    expect(model.state(saved)!.received, 1);
    model.cancel(saved);
    await first;
    expect(model.state(saved)!.phase, DownloadPhase.cancelled);
    service.onDownload = null;
    await model.download(saved, peer());
    expect(model.state(saved)!.phase, DownloadPhase.completed);
    await model.close();
  });

  test('关闭时选择器尚未返回，迟到选择不会发起下载或通知旧页面', () async {
    final gate = Completer<String?>();
    final service = DownloadStub();
    final model = DownloadsViewModel(
      service: service,
      picker: PickerStub()..onChoose = () => gate.future,
    );
    var notices = 0;
    model.addListener(() {
      notices++;
    });
    final downloading = model.download(subscription(source: peerId), peer());
    final before = notices;
    await model.close();
    gate.complete('迟到保存位置');
    await downloading;
    expect(service.calls, 0);
    expect(notices, before);
  });

  test('同一来源与共享 ID 的新登记版本不复用旧版已下载状态', () async {
    final model = DownloadsViewModel(
      service: DownloadStub(),
      picker: PickerStub(),
    );
    final old = subscription(source: peerId);
    await model.download(old, peer());
    expect(model.state(old)!.phase, DownloadPhase.completed);
    final updated = subscription(source: peerId, revision: peerId);
    expect(model.state(updated), isNull);
    await model.close();
  });

  test('iOS 来源传输失联提示保持前台，版本错误仍展示对应原因', () async {
    final service = DownloadStub()
      ..onDownload = (_) async {
        throw const SocketException('模拟失联');
      };
    final model = DownloadsViewModel(service: service, picker: PickerStub());
    final saved = subscription(source: peerId);
    final ios = peer().copyWith(platform: PeerPlatform.ios);
    await model.download(saved, ios);
    expect(model.state(saved)!.error, contains('iOS'));
    expect(model.state(saved)!.error, contains('前台'));
    service.onDownload = (_) async {
      throw const DownloadException('来源文件有更新');
    };
    await model.download(saved, ios);
    expect(model.state(saved)!.error, '来源文件有更新');
    await model.close();
  });
}
