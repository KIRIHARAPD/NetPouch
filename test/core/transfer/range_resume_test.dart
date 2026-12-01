import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/file_subscription.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/ports/download_checkpoints_store.dart';
import 'package:netpouch/core/transfer/byte_range.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/platform/local_download_target.dart';

import '../../features/workspace/downloads_view_model_test.dart'
    show PickerStub;
import 'file_download_test.dart'
    show ContentServer, advertised, provider, terminalId, shareId, version;

/// 首次响应只发送一个字节，确保暂停点由协议同步控制，不依赖网速或延迟猜测。
/// 恢复使用真实 HTTP、Windows 临时文件和最终提交，可替换响应验证拒绝边界。
class ResumeHarness {
  ResumeHarness(this.directory, this.server, this.service);
  final Directory directory;
  final ContentServer server;
  final FileDownloadService service;
  final release = Completer<void>();
  final ranges = <String?>[];
  String mode = '正常';
  String get destination => '${directory.path}/接收.txt';
  File get partial => directory
      .listSync(recursive: true)
      .whereType<File>()
      .singleWhere((f) => f.path.endsWith('content.part'));
  PausedDownload? get checkpoint =>
      service.paused(terminalId, shareId, version);

  static Future<ResumeHarness> start({
    DownloadCheckpointsStore? checkpoints,
  }) async {
    final result = ResumeHarness(
      await Directory.systemTemp.createTemp('netpouch-resume-'),
      await ContentServer.start(),
      FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        checkpoints: checkpoints,
        idleTimeout: const Duration(seconds: 1),
      ),
    );
    await result.service.restore();
    result.server.onContent = result.respond;
    return result;
  }

  Future<void> respond(HttpRequest request) async {
    final response = request.response;
    response.bufferOutput = false;
    final range = request.headers.value(HttpHeaders.rangeHeader);
    ranges.add(range);
    server.headers(response);
    try {
      if (range == null) {
        response.add([97]);
        await response.flush();
        await release.future;
        response.add([98, 99]);
      } else {
        response.statusCode = mode == '完整响应' ? 200 : 206;
        if (mode != '完整响应') {
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            mode == '错误区段' ? 'bytes 0-1/3' : 'bytes 1-2/3',
          );
        }
        if (mode == '错误版本') {
          response.headers.set(FileTransferProtocol.versionHeader, shareId);
        }
        response.add(
          mode == '完整响应'
              ? [97, 98, 99]
              : mode == '损坏内容'
              ? [98, 100]
              : [98, 99],
        );
      }
      await response.close();
    } on IOException {
      // 接收方暂停或拒绝响应会主动断开；服务端替身仍须结束自己的处理过程。
    }
  }

  Future<void> pause({bool timeout = false, bool atEnd = false}) async {
    final token = TransferCancellation();
    if (atEnd) release.complete();
    await expectLater(
      service.download(
        provider(server.address),
        advertised(),
        destination: destination,
        cancellation: token,
        onProgress: (received, _) {
          if (!timeout && received >= (atEnd ? 3 : 1)) token.pause();
        },
      ),
      throwsA(timeout ? isA<TimeoutException>() : isA<DownloadException>()),
    );
    if (!release.isCompleted) release.complete();
  }

  Future<DownloadReceipt> resume() => service.download(
    provider(server.address),
    advertised(),
    destination: destination,
    resume: true,
  );

  Future<void> close() async {
    if (!release.isCompleted) release.complete();
    await service.close();
    await server.close();
    await directory.delete(recursive: true);
  }
}

void main() {
  test('单区段解析支持开区间和截断末尾，拒绝越界、多区段与后缀区段', () {
    expect(ByteRange.parseRequest('bytes=1-', 3)!.contentRange, 'bytes 1-2/3');
    expect(ByteRange.parseRequest('bytes=0-99', 3)!.length, 3);
    for (final value in [
      'bytes=3-',
      'bytes=2-1',
      'bytes=-1',
      'bytes=0-1,2-2',
      'bytes= 0-1',
      'items=0-1',
      'bytes=999999999999999999999999-',
    ]) {
      expect(ByteRange.parseRequest(value, 3), isNull, reason: value);
    }
    expect(ByteRange.parseRequest('bytes=0-', 0), isNull);
  });

  for (final timeout in [false, true]) {
    test('${timeout ? '网络超时' : '主动暂停'}保留磁盘前缀，继续只请求剩余字节且完整校验提交', () async {
      final h = await ResumeHarness.start();
      try {
        await h.pause(timeout: timeout);
        expect(h.checkpoint!.received, 1);
        expect(await h.partial.readAsBytes(), [97]);
        expect(await File(h.destination).exists(), false);
        await h.resume();
        expect(h.ranges, [null, 'bytes=1-']);
        expect(await File(h.destination).readAsBytes(), [97, 98, 99]);
        expect(h.checkpoint, isNull);
        expect(h.directory.listSync().whereType<Directory>(), isEmpty);
      } finally {
        await h.close();
      }
    });
  }

  for (final mode in ['完整响应', '错误区段', '错误版本']) {
    test('续传遇到$mode不追加，原断点仍可再次继续', () async {
      final h = await ResumeHarness.start();
      try {
        await h.pause();
        h.mode = mode;
        await expectLater(h.resume(), throwsA(isA<DownloadException>()));
        expect(h.checkpoint!.received, 1);
        expect(await h.partial.readAsBytes(), [97]);
        h.mode = '正常';
        await h.resume();
        expect(await File(h.destination).readAsBytes(), [97, 98, 99]);
      } finally {
        await h.close();
      }
    });
  }

  test('正确区段头仍须校验合并后的整文件摘要，尾部损坏不提交', () async {
    final h = await ResumeHarness.start();
    try {
      await h.pause();
      h.mode = '损坏内容';
      await expectLater(h.resume(), throwsA(isA<DownloadException>()));
      expect(h.checkpoint, isNull);
      expect(h.directory.listSync(), isEmpty);
    } finally {
      await h.close();
    }
  });

  test('来源地址变化后仍按完整身份与版本恢复，不绑定旧地址', () async {
    final h = await ResumeHarness.start();
    final moved = await ContentServer.start();
    moved.onContent = h.respond;
    try {
      await h.pause();
      await h.service.download(
        provider(moved.address),
        advertised(),
        destination: h.destination,
        resume: true,
      );
      expect(moved.contentRequests, 1);
      expect(await File(h.destination).readAsBytes(), [97, 98, 99]);
    } finally {
      await moved.close();
      await h.close();
    }
  });

  test('续传前清单版本变化不请求内容、不破坏原断点', () async {
    final h = await ResumeHarness.start();
    try {
      await h.pause();
      h.server.metadata = advertised(revision: shareId);
      await expectLater(h.resume(), throwsA(isA<DownloadException>()));
      expect(h.ranges, [null]);
      expect(h.checkpoint!.received, 1);
      expect(await h.partial.readAsBytes(), [97]);
    } finally {
      await h.close();
    }
  });

  for (final bytes in [
    [100],
    [97, 98],
  ]) {
    test('本地前缀被${bytes.length == 1 ? '同长篡改' : '改变长度'}时拒绝续传并清理', () async {
      final h = await ResumeHarness.start();
      try {
        await h.pause();
        await h.partial.writeAsBytes(bytes);
        await expectLater(h.resume(), throwsA(isA<DownloadException>()));
        expect(h.ranges, [null]);
        expect(h.checkpoint, isNull);
        expect(h.directory.listSync(), isEmpty);
      } finally {
        await h.close();
      }
    });
  }

  test('完整接收后的暂停继续直接校验提交，不发送越界 Range', () async {
    final h = await ResumeHarness.start();
    try {
      await h.pause(atEnd: true);
      expect(h.checkpoint!.received, 3);
      await h.resume();
      expect(h.ranges, [null]);
      expect(await File(h.destination).readAsBytes(), [97, 98, 99]);
    } finally {
      await h.close();
    }
  });

  for (final exit in [false, true]) {
    test('${exit ? '关闭服务' : '取消暂停任务'}清理临时文件，不留下可恢复状态', () async {
      final h = await ResumeHarness.start();
      try {
        await h.pause();
        if (exit) {
          await h.service.close();
        } else {
          await h.service.discard(terminalId, shareId, version);
        }
        expect(h.checkpoint, isNull);
        expect(h.directory.listSync(), isEmpty);
      } finally {
        await h.close();
      }
    });
  }

  test('下载状态区分暂停和取消，继续沿用保存位置且不重复打开选择器', () async {
    final h = await ResumeHarness.start();
    final picker = PickerStub()..selected = h.destination;
    final model = DownloadsViewModel(service: h.service, picker: picker);
    final saved = FileSubscription(
      sourceTerminalId: terminalId,
      sourceName: '提供方',
      sourcePlatform: PeerPlatform.windows,
      file: advertised(),
      createdAt: DateTime.utc(2026),
    );
    var shouldPause = true;
    model.addListener(() {
      if (shouldPause && model.state(saved)?.received == 1) {
        shouldPause = false;
        model.pause(saved);
      }
    });
    try {
      await model.download(saved, provider(h.server.address));
      expect(model.state(saved)!.phase, DownloadPhase.paused);
      expect(model.canResume(saved), true);
      h.release.complete();
      await model.download(saved, provider(h.server.address));
      expect(model.state(saved)!.phase, DownloadPhase.completed);
      expect(picker.calls, 1);
      expect(h.ranges, [null, 'bytes=1-']);
    } finally {
      await model.close();
      await h.close();
    }
  });
}
