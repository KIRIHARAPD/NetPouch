import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/file_subscription.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';

import '../../core/transfer/file_download_test.dart' show MemoryTargetFactory;
import '../../core/transfer/file_download_test.dart' show provider;
import '../../core/transfer/range_resume_test.dart' show ResumeHarness;
import '../../core/transfer/save_completed_test.dart'
    show savedSubscription, SaveHarness;
import '../../app/app_bootstrap_test.dart' show RealHttpOverrides;
import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription;
import 'downloads_view_model_test.dart' show PickerStub;
import 'terminal_selection_test.dart' show peer, peerId;

String taskId(int n) =>
    '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';

/// 记录真正进入执行层的请求，使用令牌配合闸门验证串行、取消和重试。
class QueuedService extends FileDownloadService {
  QueuedService() : super(targets: MemoryTargetFactory());
  final requests = <String>[];
  final sources = <Peer>[];
  Future<void> Function(SharedFileMetadata, TransferCancellation)? onDownload;
  int concurrent = 0;
  int maxConcurrent = 0;
  @override
  Future<DownloadReceipt> download(
    Peer peer,
    SharedFileMetadata expected, {
    required String destination,
    bool resume = false,
    TransferCancellation? cancellation,
    void Function(int, int)? onProgress,
    String? taskId,
    bool staging = false,
  }) async {
    requests.add(expected.shareId);
    sources.add(peer);
    concurrent++;
    if (concurrent > maxConcurrent) maxConcurrent = concurrent;
    try {
      onProgress?.call(1, expected.sizeBytes);
      await onDownload?.call(expected, cancellation!);
      cancellation?.check();
      return DownloadReceipt(
        path: destination,
        sizeBytes: expected.sizeBytes,
        sha256Hex: '测试摘要',
      );
    } finally {
      concurrent--;
    }
  }
}

void main() {
  final a = subscription(source: peerId, id: taskId(1));
  final b = subscription(source: peerId, id: taskId(2));
  final c = subscription(source: peerId, id: taskId(3));
  final d = subscription(source: peerId, id: taskId(4));

  test(
    '真实 HTTP 接收超时后自动重试，沿用临时前缀并只请求剩余区段',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final h = await ResumeHarness.start();
      final picker = PickerStub()..selected = h.destination;
      final model = DownloadsViewModel(
        service: h.service,
        picker: picker,
        retryBaseDelay: Duration.zero,
      );
      final saved = savedSubscription();
      model.addListener(() {
        if (model.state(saved)?.phase == DownloadPhase.retrying &&
            !h.release.isCompleted) {
          h.release.complete();
        }
      });
      try {
        await model.download(saved, provider(h.server.address));
        expect(model.state(saved)!.phase, DownloadPhase.completed);
        expect(h.ranges, [null, 'bytes=1-']);
        expect(picker.calls, 1);
        expect(await File(h.destination).readAsString(), 'abc');
      } finally {
        await model.close();
        await h.close();
      }
    }, RealHttpOverrides()),
  );

  test(
    '排队的离线另存与选择器串行，取消前一选择后仍可完成本地保存',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final h = await SaveHarness.start();
      await h.failSaving();
      final source = provider(h.server.address);
      await h.server.close();
      final saved = savedSubscription();
      final waiting = FileSubscription(
        sourceTerminalId: saved.sourceTerminalId,
        sourceName: saved.sourceName,
        sourcePlatform: saved.sourcePlatform,
        file: SharedFileMetadata(
          shareId: taskId(20),
          name: '等待.txt',
          sizeBytes: 3,
          version: saved.file.version,
        ),
        createdAt: DateTime.utc(2026),
      );
      final gate = Completer<String?>();
      final path = '${h.directory.path}/排队另存.txt';
      final picker = PickerStub();
      picker.onChoose = () =>
          picker.calls == 1 ? gate.future : Future.value(path);
      final model = DownloadsViewModel(service: h.service, picker: picker);
      try {
        final selecting = model.download(waiting, source);
        final saving = model.save(saved, chooseLocation: true);
        expect(model.state(saved)!.phase, DownloadPhase.queued);
        expect(picker.calls, 1);
        gate.complete(null);
        await Future.wait([selecting, saving]);
        expect(model.state(saved)!.phase, DownloadPhase.completed);
        expect(await File(path).readAsString(), 'abc');
        expect(h.server.contentRequests, 1);
      } finally {
        await model.close();
        await h.close();
      }
    }, RealHttpOverrides()),
  );

  test('重试前重新读取来源地址，前一次失败不会固定旧 IP', () async {
    final changed = peer().copyWith(
      addresses: [PeerAddress(host: '127.0.0.3', port: 45678)],
    );
    final service = QueuedService();
    final model = DownloadsViewModel(
      service: service,
      picker: PickerStub(),
      retryBaseDelay: Duration.zero,
    );
    service.onDownload = (_, _) async {
      if (service.requests.length == 1) {
        model.updatePeers([changed]);
        throw const SocketException('旧地址失效');
      }
    };
    await model.download(a, peer());
    expect(model.state(a)!.phase, DownloadPhase.completed);
    expect(service.sources.last.addresses, changed.addresses);
    await model.close();
  });

  testWidgets('默认网络重试严格等待一秒和两秒，期间不发起额外请求', (tester) async {
    final service = QueuedService()
      ..onDownload = (_, _) async {
        throw const SocketException('模拟断网');
      };
    final model = DownloadsViewModel(service: service, picker: PickerStub());
    final downloading = model.download(a, peer());
    await tester.pump();
    expect(service.requests, hasLength(1));
    await tester.pump(const Duration(milliseconds: 999));
    expect(service.requests, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    expect(service.requests, hasLength(2));
    await tester.pump(const Duration(milliseconds: 1999));
    expect(service.requests, hasLength(2));
    await tester.pump(const Duration(milliseconds: 1));
    await downloading;
    expect(service.requests, hasLength(3));
    await model.close();
  });

  test('退出立即终止退避并撤销排队项，不等待长重试计时', () async {
    final service = QueuedService()
      ..onDownload = (_, _) async {
        throw const SocketException('模拟断网');
      };
    final model = DownloadsViewModel(
      service: service,
      picker: PickerStub(),
      retryBaseDelay: const Duration(minutes: 1),
    );
    final retrying = Completer<void>();
    model.addListener(() {
      if (model.state(a)?.phase == DownloadPhase.retrying &&
          !retrying.isCompleted) {
        retrying.complete();
      }
    });
    final first = model.download(a, peer());
    final second = model.download(b, peer());
    await retrying.future;
    await model.close();
    await Future.wait([first, second]);
    expect(service.requests, hasLength(1));
  });

  test('按顺序执行等待任务，同一文件重复点击立即返回且只打开一次选择器', () async {
    final gate = Completer<void>();
    final service = QueuedService()
      ..onDownload = (file, _) async {
        if (file.shareId == a.file.shareId) await gate.future;
      };
    final picker = PickerStub();
    final model = DownloadsViewModel(service: service, picker: picker);
    final first = model.download(a, peer());
    final second = model.download(b, peer());
    final third = model.download(c, peer());
    await model.download(a, peer());
    await model.download(b, peer());
    expect(model.state(b)!.phase, DownloadPhase.queued);
    expect(picker.calls, 1);
    expect(model.waitingCount, 2);
    gate.complete();
    await Future.wait([first, second, third]);
    expect(service.requests, [a.file.shareId, b.file.shareId, c.file.shareId]);
    expect(service.maxConcurrent, 1);
    expect(picker.calls, 3);
    expect(model.busy, false);
    await model.close();
  });

  test('等待区达到上限时拒绝新任务，已有任务和顺序保持不变', () async {
    final gate = Completer<void>();
    final service = QueuedService()
      ..onDownload = (file, _) async {
        if (file.shareId == a.file.shareId) await gate.future;
      };
    final picker = PickerStub();
    final model = DownloadsViewModel(
      service: service,
      picker: picker,
      maxWaiting: 2,
    );
    final jobs = [
      model.download(a, peer()),
      model.download(b, peer()),
      model.download(c, peer()),
    ];
    await model.download(d, peer());
    expect(model.state(d)!.error, contains('已满'));
    expect(model.waitingCount, 2);
    expect(picker.calls, 1);
    gate.complete();
    await Future.wait(jobs);
    expect(service.requests, [a.file.shareId, b.file.shareId, c.file.shareId]);
    await model.close();
  });

  test('取消排队项不打开对话框、不请求文件，后续项仍可执行', () async {
    final gate = Completer<void>();
    final service = QueuedService()
      ..onDownload = (file, _) async {
        if (file.shareId == a.file.shareId) await gate.future;
      };
    final model = DownloadsViewModel(service: service, picker: PickerStub());
    final first = model.download(a, peer());
    final cancelled = model.download(b, peer());
    final third = model.download(c, peer());
    await model.cancel(b);
    await cancelled;
    expect(model.state(b)!.phase, DownloadPhase.cancelled);
    gate.complete();
    await Future.wait([first, third]);
    expect(service.requests, [a.file.shareId, c.file.shareId]);
    await model.close();
  });

  test('暂停排队任务不会随队列释放或来源上线自动继续，须再次点击', () async {
    final gate = Completer<void>();
    final service = QueuedService()
      ..onDownload = (file, _) async {
        if (file.shareId == a.file.shareId) await gate.future;
      };
    final model = DownloadsViewModel(service: service, picker: PickerStub());
    final first = model.download(a, peer());
    final paused = model.download(b, peer());
    model.pause(b);
    await paused;
    model.updatePeers([peer()]);
    gate.complete();
    await first;
    expect(model.state(b)!.phase, DownloadPhase.paused);
    expect(service.requests, [a.file.shareId]);
    await model.download(b, peer());
    expect(service.requests, [a.file.shareId, b.file.shareId]);
    await model.close();
  });

  test('关闭时撤销全部等待请求，迟到选择不能启动旧任务', () async {
    final gate = Completer<String?>();
    final picker = PickerStub()..onChoose = () => gate.future;
    final service = QueuedService();
    final model = DownloadsViewModel(service: service, picker: picker);
    final first = model.download(a, peer());
    final waiting = model.download(b, peer());
    await model.close();
    await waiting;
    gate.complete('迟到路径');
    await first;
    expect(picker.calls, 1);
    expect(service.requests, isEmpty);
  });

  test('网络错误最多重试两次，沿用保存位置并在达到上限后停止', () async {
    final service = QueuedService()
      ..onDownload = (_, _) async {
        throw const SocketException('模拟断网');
      };
    final picker = PickerStub();
    final model = DownloadsViewModel(
      service: service,
      picker: picker,
      retryBaseDelay: Duration.zero,
    );
    await model.download(a, peer());
    expect(service.requests, hasLength(3));
    expect(picker.calls, 1);
    expect(model.state(a)!.phase, DownloadPhase.failed);
    expect(service.maxConcurrent, 1);
    await model.close();
  });

  test('退避等待可被暂停立即打断，手动继续沿用已选路径', () async {
    final service = QueuedService()
      ..onDownload = (_, _) async {
        throw const SocketException('模拟断网');
      };
    final picker = PickerStub();
    final model = DownloadsViewModel(
      service: service,
      picker: picker,
      retryBaseDelay: const Duration(minutes: 1),
    );
    model.addListener(() {
      if (model.state(a)?.phase == DownloadPhase.retrying) model.pause(a);
    });
    await model.download(a, peer());
    expect(service.requests, hasLength(1));
    expect(model.state(a)!.phase, DownloadPhase.paused);
    service.onDownload = null;
    await model.download(a, peer());
    expect(model.state(a)!.phase, DownloadPhase.completed);
    expect(picker.calls, 1);
    await model.close();
  });

  test('版本或完整性错误不进入网络自动重试', () async {
    final service = QueuedService()
      ..onDownload = (_, _) async {
        throw const DownloadException('来源版本不匹配');
      };
    final model = DownloadsViewModel(
      service: service,
      picker: PickerStub(),
      retryBaseDelay: Duration.zero,
    );
    await model.download(a, peer());
    expect(service.requests, hasLength(1));
    expect(model.state(a)!.error, '来源版本不匹配');
    await model.close();
  });

  test('iOS 网络中断不自动重试，保留切回前台提示', () async {
    final service = QueuedService()
      ..onDownload = (_, _) async {
        throw const SocketException('模拟挂起');
      };
    final model = DownloadsViewModel(
      service: service,
      picker: PickerStub(),
      retryBaseDelay: Duration.zero,
    );
    await model.download(a, peer().copyWith(platform: PeerPlatform.ios));
    expect(service.requests, hasLength(1));
    expect(model.state(a)!.error, contains('前台'));
    await model.close();
  });

  for (final disappears in [false, true]) {
    test('排队开始前来源${disappears ? '消失则停止' : '换址则使用最新地址'}', () async {
      final gate = Completer<void>();
      final service = QueuedService()
        ..onDownload = (file, _) async {
          if (file.shareId == a.file.shareId) await gate.future;
        };
      final picker = PickerStub();
      final model = DownloadsViewModel(service: service, picker: picker);
      final first = model.download(a, peer());
      final queued = model.download(b, peer());
      await Future<void>.delayed(Duration.zero);
      final changed = peer().copyWith(
        addresses: [PeerAddress(host: '127.0.0.2', port: 43210)],
      );
      model.updatePeers(disappears ? [] : [changed]);
      gate.complete();
      await Future.wait([first, queued]);
      if (disappears) {
        expect(service.requests, hasLength(1));
        expect(picker.calls, 1);
        expect(model.state(b)!.error, contains('不可达'));
      } else {
        expect(service.sources.last.addresses, changed.addresses);
      }
      await model.close();
    });
  }
}
