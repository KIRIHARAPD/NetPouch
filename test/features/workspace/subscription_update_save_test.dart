import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/file_subscription.dart';
import 'package:netpouch/core/ports/subscriptions_store.dart';
import 'package:netpouch/core/ports/subscription_updates_store.dart';
import 'package:netpouch/core/models/subscription_update.dart';
import 'package:netpouch/core/models/local_copy.dart';
import 'package:netpouch/core/ports/local_copies_store.dart';
import 'package:netpouch/core/ports/file_replacement_service.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/core/subscriptions/subscription_updates_repository.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/core/transfer/local_copies_repository.dart';
import 'package:netpouch/core/transfer/transfer_history_repository.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/storage/download_checkpoints_json_store.dart';
import 'package:netpouch/storage/local_copies_json_store.dart';
import 'package:netpouch/storage/subscriptions_json_store.dart';
import 'package:netpouch/storage/subscription_updates_json_store.dart';

import '../../core/transfer/file_download_test.dart'
    show ContentServer, advertised, provider, terminalId, shareId;
import '../../core/transfer/local_copy_test.dart' show receiptAt;
import '../../core/transfer/save_completed_test.dart' show savedSubscription;
import 'downloads_view_model_test.dart' show PickerStub;
import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription;

const updatedVersion = '919108f7-52d1-4320-9bac-f847db4148ac';

class RetrySubscriptionStore implements SubscriptionsStore {
  RetrySubscriptionStore(this.native);
  final SubscriptionsJsonStore native;
  bool fail = false;
  Completer<void>? gate;
  Completer<void>? entered;
  @override
  Future<List<FileSubscription>> load() => native.load();
  @override
  Future<void> save(List<FileSubscription> subscriptions) async {
    if (gate != null) {
      if (!(entered?.isCompleted ?? true)) entered!.complete();
      await gate!.future;
    }
    if (fail) throw const FileSystemException('模拟订阅登记失败');
    await native.save(subscriptions);
  }
}

/// 真实 HTTP、Windows 文件与独立 JSON 清单，确保重启不依赖旧对象或运行内缓存。
class UpdateHarness {
  UpdateHarness(this.directory, this.server);
  final Directory directory;
  final ContentServer server;
  late final source = provider(server.address);
  late SubscriptionsRepository subscriptions;
  late SubscriptionUpdatesRepository updates;
  late LocalCopiesRepository copies;
  late FileDownloadService service;
  late DownloadsViewModel model;
  late PickerStub picker;
  late RetrySubscriptionStore subscriptionStore;
  SubscriptionUpdatesStore Function(SubscriptionUpdatesStore)? wrapUpdates;
  LocalCopiesStore Function(LocalCopiesStore)? wrapCopies;
  FileReplacementService? replacements;
  TransferHistoryRepository? history;
  FileSubscription get subscription => subscriptions.subscriptions.single;
  String get destination => '${directory.path}/新版.txt';
  File get oldFile => File('${directory.path}/原副本.txt');
  File get journal => File('${directory.path}/data/subscription_updates.json');
  DownloadCheckpointsJsonStore get checkpoints => DownloadCheckpointsJsonStore(
    File('${directory.path}/data/download_checkpoints.json'),
  );
  static Future<UpdateHarness> start({
    SubscriptionUpdatesStore Function(SubscriptionUpdatesStore)? wrapUpdates,
    LocalCopiesStore Function(LocalCopiesStore)? wrapCopies,
    FileReplacementService? replacements,
    TransferHistoryRepository? history,
  }) async {
    final h = UpdateHarness(
      await Directory.systemTemp.createTemp('netpouch-update-save-'),
      await ContentServer.start(),
    );
    h.server.metadata = advertised(revision: updatedVersion);
    h.wrapUpdates = wrapUpdates;
    h.wrapCopies = wrapCopies;
    h.replacements = replacements;
    h.history = history;
    await h.open();
    await h.subscriptions.add(savedSubscription());
    await h.oldFile.writeAsString('用户修改过的本地内容');
    await h.copies.record((
      terminalId,
      shareId,
      h.subscription.file.version,
    ), receiptAt(h.oldFile.path));
    return h;
  }

  Future<void> open() async {
    subscriptionStore = RetrySubscriptionStore(
      SubscriptionsJsonStore(File('${directory.path}/data/subscriptions.json')),
    );
    subscriptions = SubscriptionsRepository(store: subscriptionStore);
    await subscriptions.restore();
    final updateStore = SubscriptionUpdatesJsonStore(journal);
    updates = SubscriptionUpdatesRepository(
      wrapUpdates?.call(updateStore) ?? updateStore,
    );
    await updates.restore();
    final copyStore = LocalCopiesJsonStore(
      File('${directory.path}/data/local_copies.json'),
    );
    copies = LocalCopiesRepository(wrapCopies?.call(copyStore) ?? copyStore);
    await copies.restore();
    service = FileDownloadService(
      targets: LocalDownloadTargetFactory(),
      checkpoints: checkpoints,
      localCopies: copies,
      history: history,
    );
    await service.restore();
    picker = PickerStub()..selected = destination;
    model = DownloadsViewModel(
      service: service,
      subscriptions: subscriptions,
      updates: updates,
      picker: picker,
      maxNetworkRetries: 0,
      replacements: replacements,
    );
  }

  Future<bool> save({bool chooseLocation = false}) => model.saveUpdateAs(
    subscription,
    latest: server.metadata,
    peer: source,
    isCurrent: () => true,
    chooseLocation: chooseLocation,
  );
  Future<void> restart() async {
    await model.close();
    await subscriptions.close();
    await open();
  }

  Future<void> close() async {
    await model.close();
    await subscriptions.close();
    await server.close();
    await history?.close();
    await directory.delete(recursive: true);
  }
}

/// 仅控制意图落盘，验证失败与退出发生在内容请求之前，旧文件不参与故障注入。
class UpdateStoreGate implements SubscriptionUpdatesStore {
  UpdateStoreGate(this.native);
  final SubscriptionUpdatesStore native;
  bool fail = false;
  Completer<void>? gate;
  final entered = Completer<void>();
  @override
  Future<List<SubscriptionUpdate>> load() => native.load();
  @override
  Future<void> save(List<SubscriptionUpdate> updates) async {
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    if (fail) throw const FileSystemException('模拟新版意图写盘失败');
    await native.save(updates);
  }
}

class RetryCopiesStore implements LocalCopiesStore {
  RetryCopiesStore(this.native);
  final LocalCopiesStore native;
  bool fail = false;
  @override
  Future<List<LocalCopy>> load() => native.load();
  @override
  Future<void> save(List<LocalCopy> copies) async {
    if (fail) throw const FileSystemException('模拟新版基线保存失败');
    await native.save(copies);
  }
}

void main() {
  test('已提交但基线失败时取消新版会撤销完整断点，重启不复活任务且保留最终文件', () async {
    late RetryCopiesStore store;
    final h = await UpdateHarness.start(
      wrapCopies: (native) => store = RetryCopiesStore(native),
    );
    try {
      final oldVersion = h.subscription.file.version;
      store.fail = true;
      expect(await h.save(), false);
      expect((await h.checkpoints.load()).single.readyToSave, true);
      expect(h.model.updateState(h.subscription)!.error, contains('校验基线记录失败'));
      await h.model.cancelUpdate(h.subscription);
      expect(await h.checkpoints.load(), isEmpty);
      expect(h.updates.find(h.subscription.key), isNull);
      h.wrapCopies = null;
      await h.restart();
      expect(h.model.hasPendingUpdate(h.subscription), false);
      expect(h.subscription.file.version, oldVersion);
      expect(await File(h.destination).readAsString(), 'abc');
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
    } finally {
      await h.close();
    }
  });

  test('新版接收占用同一运行槽，普通下载排队后暂停不会中断新版或打开额外选择器', () async {
    final h = await UpdateHarness.start();
    final release = Completer<void>();
    final entered = Completer<void>();
    try {
      final old = h.subscription;
      h.server.onContent = (request) async {
        request.response.bufferOutput = false;
        h.server.headers(request.response);
        request.response.add([97]);
        await request.response.flush();
        await release.future;
        request.response.add([98, 99]);
        await request.response.close();
      };
      void progressed() {
        if (h.model.updateState(old)?.received == 1 && !entered.isCompleted) {
          entered.complete();
        }
      }

      h.model.addListener(progressed);
      final first = h.save();
      await entered.future;
      final other = subscription(source: terminalId, id: updatedVersion);
      final waiting = h.model.download(other, h.source);
      expect(h.model.state(other)!.phase, DownloadPhase.queued);
      expect(h.picker.calls, 1);
      h.model.pause(other);
      await waiting;
      expect(h.model.updateState(old)!.phase, DownloadPhase.downloading);
      release.complete();
      expect(await first, true);
      h.model.removeListener(progressed);
      expect(h.picker.calls, 1);
      expect(h.server.contentRequests, 1);
    } finally {
      if (!release.isCompleted) release.complete();
      await h.close();
    }
  });

  test('待保存新版另选位置时退出不被选择器阻塞，迟到路径不迁移内容或更新订阅', () async {
    final h = await UpdateHarness.start();
    final gate = Completer<String?>();
    try {
      final oldVersion = h.subscription.file.version;
      h.server.onContent = (request) async {
        await File(h.destination).writeAsString('外部文件');
        h.server.headers(request.response);
        request.response.add([97, 98, 99]);
        await request.response.close();
      };
      expect(await h.save(), false);
      h.picker.onChoose = () => gate.future;
      final pending = h.save(chooseLocation: true);
      await Future<void>.delayed(Duration.zero);
      expect(
        h.model.updateState(h.subscription)!.phase,
        DownloadPhase.choosing,
      );
      await h.model.close();
      final latePath = '${h.directory.path}/迟到位置.txt';
      gate.complete(latePath);
      expect(await pending, false);
      expect(await File(latePath).exists(), false);
      expect(await File(h.destination).readAsString(), '外部文件');
      await h.restart();
      expect(h.subscription.file.version, oldVersion);
      expect(
        h.model.updateState(h.subscription)!.phase,
        DownloadPhase.awaitingSave,
      );
    } finally {
      if (!gate.isCompleted) gate.complete(null);
      await h.close();
    }
  });

  test('取消已保存但未登记的任务后，重新另存遵守新选择的位置，不借用旧副本', () async {
    final h = await UpdateHarness.start();
    try {
      h.subscriptionStore.fail = true;
      expect(await h.save(), false);
      await h.model.cancelUpdate(h.subscription);
      h.subscriptionStore.fail = false;
      final nextPath = '${h.directory.path}/重新另存.txt';
      h.picker.selected = nextPath;
      expect(await h.save(), true);
      expect(h.server.contentRequests, 2);
      expect(await File(nextPath).readAsString(), 'abc');
      expect(await File(h.destination).readAsString(), 'abc');
      expect(h.model.state(h.subscription)!.path, File(nextPath).absolute.path);
    } finally {
      await h.close();
    }
  });
  test('意图保存失败不接收内容，修复后可重新另存', () async {
    late UpdateStoreGate store;
    final h = await UpdateHarness.start(
      wrapUpdates: (native) => store = UpdateStoreGate(native)..fail = true,
    );
    try {
      final old = h.subscription;
      expect(await h.save(), false);
      expect(h.model.updateState(old)!.error, contains('无法保存新版任务记录'));
      expect(h.server.contentRequests, 0);
      expect(h.updates.find(old.key), isNull);
      expect(await File(h.destination).exists(), false);
      expect(h.subscription, same(old));
      store.fail = false;
      expect(await h.save(), true);
    } finally {
      await h.close();
    }
  });

  test('退出等意图写盘结束，恢复无进度任务但不自动请求网络', () async {
    late UpdateStoreGate store;
    final h = await UpdateHarness.start(
      wrapUpdates: (native) =>
          store = UpdateStoreGate(native)..gate = Completer<void>(),
    );
    try {
      final saving = h.save();
      await store.entered.future;
      var closed = false;
      final closing = h.model.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, false);
      store.gate!.complete();
      expect(await saving, false);
      await closing;
      h.wrapUpdates = null;
      await h.restart();
      expect(h.server.contentRequests, 0);
      expect(h.model.updateState(h.subscription)!.received, 0);
      expect(h.model.updateTask(h.subscription)!.file.version, updatedVersion);
      expect(await h.save(), true);
    } finally {
      if (!(store.gate?.isCompleted ?? true)) store.gate!.complete();
      await h.close();
    }
  });

  test('登记写盘已开始时退出会等候完成，重启不重复下载或回退成功登记', () async {
    final h = await UpdateHarness.start();
    final gate = Completer<void>();
    try {
      h.subscriptionStore.gate = gate;
      h.subscriptionStore.entered = Completer<void>();
      final saving = h.save();
      await h.subscriptionStore.entered!.future;
      var closed = false;
      final closing = h.model.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, false);
      gate.complete();
      expect(await saving, true);
      await closing;
      await h.restart();
      expect(h.subscription.file.version, updatedVersion);
      expect(h.updates.find(h.subscription.key), isNull);
      expect(h.server.contentRequests, 1);
      expect(await File(h.destination).readAsString(), 'abc');
    } finally {
      if (!gate.isCompleted) gate.complete();
      await h.close();
    }
  });

  test('接收中重订阅同一对象也拒绝旧任务登记，避免旧完成结果穿越撤销', () async {
    final h = await UpdateHarness.start();
    try {
      final old = h.subscription;
      h.server.onContent = (request) async {
        await h.subscriptions.remove(old.sourceTerminalId, old.file.shareId);
        await h.subscriptions.add(old);
        h.server.headers(request.response);
        request.response.add([97, 98, 99]);
        await request.response.close();
      };
      expect(await h.save(), false);
      expect(h.subscription, same(old));
      expect(h.model.updateState(old)!.error, contains('订阅已变化'));
      expect(await File(h.destination).readAsString(), 'abc');
    } finally {
      await h.close();
    }
  });

  test('提交期间目标重名保留外部文件，重启后可离线另选位置保存新版', () async {
    final h = await UpdateHarness.start();
    try {
      final oldVersion = h.subscription.file.version;
      h.server.onContent = (request) async {
        await File(h.destination).writeAsString('外部程序创建的文件');
        h.server.headers(request.response);
        request.response.add([97, 98, 99]);
        await request.response.close();
      };
      expect(await h.save(), false);
      expect(h.subscription.file.version, oldVersion);
      expect(
        h.model.updateState(h.subscription)!.phase,
        DownloadPhase.awaitingSave,
      );
      await h.restart();
      await h.server.close();
      h.picker.selected = '${h.directory.path}/换个位置.txt';
      expect(await h.save(chooseLocation: true), true);
      expect(h.subscription.file.version, updatedVersion);
      expect(await File(h.destination).readAsString(), '外部程序创建的文件');
      expect(await File(h.picker.selected!).readAsString(), 'abc');
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
      expect(h.server.contentRequests, 1);
    } finally {
      await h.close();
    }
  });

  test('新版另存完成后才更新订阅，旧本地修改保留，重启恢复新登记与两份基线', () async {
    final h = await UpdateHarness.start();
    try {
      final previous = h.subscription;
      h.server.onContent = (request) async {
        expect(h.subscription, same(previous));
        expect(h.updates.find(previous.key), isNotNull);
        h.server.headers(request.response);
        request.response.add([97, 98, 99]);
        await request.response.close();
      };
      expect(await h.save(), true);
      expect(h.subscription.file.version, updatedVersion);
      expect(h.subscription.createdAt, previous.createdAt);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
      expect(await File(h.destination).readAsString(), 'abc');
      expect(h.updates.find(previous.key), isNull);
      expect(await h.checkpoints.load(), isEmpty);
      await h.restart();
      expect(h.subscription.file.version, updatedVersion);
      expect(h.model.state(h.subscription)!.phase, DownloadPhase.completed);
      expect(
        h.copies.latest(terminalId, shareId, previous.file.version)!.path,
        h.oldFile.path,
      );
      expect(
        h.copies.latest(terminalId, shareId, updatedVersion)!.path,
        h.destination,
      );
    } finally {
      await h.close();
    }
  });

  test('取消选择和选择器迟到返回都不登记任务、不下载、不改旧文件', () async {
    final h = await UpdateHarness.start();
    try {
      final previous = h.subscription;
      h.picker.selected = null;
      expect(await h.save(), false);
      expect(h.updates.find(previous.key), isNull);
      expect(h.server.contentRequests, 0);
      final gate = Completer<String?>();
      h.picker.onChoose = () => gate.future;
      final pending = h.save();
      await Future<void>.delayed(Duration.zero);
      await h.model.close();
      gate.complete(h.destination);
      expect(await pending, false);
      expect(h.server.contentRequests, 0);
      expect(await File(h.destination).exists(), false);
      expect(h.subscription, same(previous));
    } finally {
      await h.close();
    }
  });

  test('新版摘要失败保留旧订阅和本地修改，取消只清理新版任务', () async {
    final h = await UpdateHarness.start();
    try {
      final previous = h.subscription;
      h.server.onContent = (request) async {
        h.server.headers(request.response);
        request.response.add([97, 98, 100]);
        await request.response.close();
      };
      expect(await h.save(), false);
      expect(h.subscription, same(previous));
      expect(await File(h.destination).exists(), false);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
      await h.model.cancelUpdate(previous);
      expect(h.updates.find(previous.key), isNull);
      expect(await h.checkpoints.load(), isEmpty);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
    } finally {
      await h.close();
    }
  });

  test('暂停新版后重启继续按原新版续传，不重选位置也不提前更新旧登记', () async {
    final h = await UpdateHarness.start();
    final gate = Completer<void>();
    final ranges = <String?>[];
    try {
      final oldVersion = h.subscription.file.version;
      h.server.onContent = (request) async {
        final response = request.response;
        response.bufferOutput = false;
        final range = request.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        h.server.headers(response);
        try {
          if (range == null) {
            response.add([97]);
            await response.flush();
            await gate.future;
            response.add([98, 99]);
          } else {
            response.statusCode = 206;
            response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 1-2/3');
            response.add([98, 99]);
          }
          await response.close();
        } on IOException {
          /* 暂停会断开首次响应。 */
        }
      };
      var paused = false;
      void changed() {
        if (!paused && h.model.updateState(h.subscription)?.received == 1) {
          paused = true;
          h.model.pauseUpdate(h.subscription);
        }
      }

      h.model.addListener(changed);
      expect(await h.save(), false);
      h.model.removeListener(changed);
      expect(h.subscription.file.version, oldVersion);
      expect(h.model.updateState(h.subscription)!.phase, DownloadPhase.paused);
      await h.restart();
      expect(h.model.updateTask(h.subscription)!.file.version, updatedVersion);
      expect(h.model.updateState(h.subscription)!.received, 1);
      expect(await h.save(), true);
      expect(ranges, [null, 'bytes=1-']);
      expect(h.picker.calls, 0);
      expect(h.subscription.file.version, updatedVersion);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
    } finally {
      if (!gate.isCompleted) gate.complete();
      await h.close();
    }
  });

  test('文件已提交但订阅持久化失败，重启后离线重试登记，不重复下载', () async {
    final h = await UpdateHarness.start();
    try {
      final oldVersion = h.subscription.file.version;
      h.subscriptionStore.fail = true;
      expect(await h.save(), false);
      expect(h.subscription.file.version, oldVersion);
      expect(
        h.model.updateState(h.subscription)!.phase,
        DownloadPhase.completed,
      );
      expect(h.model.updateState(h.subscription)!.error, contains('订阅登记失败'));
      expect(await File(h.destination).readAsString(), 'abc');
      await h.restart();
      await h.server.close();
      expect(await h.model.saveUpdateAs(h.subscription), true);
      expect(h.subscription.file.version, updatedVersion);
      expect(h.server.contentRequests, 1);
      expect(h.picker.calls, 0);
    } finally {
      await h.close();
    }
  });

  test('登记重试前副本被修改时拒绝接受新版，取消任务保留已保存文件', () async {
    final h = await UpdateHarness.start();
    try {
      final oldVersion = h.subscription.file.version;
      h.subscriptionStore.fail = true;
      await h.save();
      await File(h.destination).writeAsString('abd');
      await h.restart();
      expect(await h.model.saveUpdateAs(h.subscription), false);
      expect(h.subscription.file.version, oldVersion);
      expect(h.model.updateState(h.subscription)!.error, contains('新版文件已变化'));
      await h.model.cancelUpdate(h.subscription);
      expect(await File(h.destination).readAsString(), 'abd');
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
    } finally {
      await h.close();
    }
  });

  test('接收期间撤销订阅，迟到完成文件不能重新创建订阅', () async {
    final h = await UpdateHarness.start();
    try {
      final old = h.subscription;
      h.server.onContent = (request) async {
        await h.subscriptions.remove(old.sourceTerminalId, old.file.shareId);
        h.server.headers(request.response);
        request.response.add([97, 98, 99]);
        await request.response.close();
      };
      expect(await h.save(), false);
      expect(h.subscriptions.subscriptions, isEmpty);
      expect(h.model.updateState(old)!.error, contains('订阅已变化'));
      expect(await File(h.destination).readAsString(), 'abc');
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
    } finally {
      await h.close();
    }
  });

  test('选择位置期间来源预览失效时不接收新版，重复点击不重复打开选择器', () async {
    final h = await UpdateHarness.start();
    try {
      final gate = Completer<String?>();
      h.picker.onChoose = () => gate.future;
      var current = true;
      final first = h.model.saveUpdateAs(
        h.subscription,
        latest: h.server.metadata,
        peer: provider(h.server.address),
        isCurrent: () => current,
      );
      await Future<void>.delayed(Duration.zero);
      expect(await h.save(), false);
      current = false;
      gate.complete(h.destination);
      expect(await first, false);
      expect(h.picker.calls, 1);
      expect(h.server.contentRequests, 0);
      expect(h.updates.find(h.subscription.key), isNull);
    } finally {
      await h.close();
    }
  });
}
