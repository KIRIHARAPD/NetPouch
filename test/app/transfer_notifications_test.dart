import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/transfer_notifications.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/ports/notification_host.dart';
import 'package:netpouch/core/transfer/transfer_history_repository.dart';
import 'package:netpouch/features/settings/notification_settings.dart';

import '../core/transfer/transfer_history_repository_test.dart';
import 'app_bootstrap_test.dart' show finish;

class NoticeStore implements NotificationSettingsStore {
  bool value = false, fail = false;
  Completer<void>? gate;
  @override
  Future<bool> load() async => value;
  @override
  Future<void> save(bool enabled) async {
    await gate?.future;
    if (fail) throw StateError('模拟通知设置保存失败');
    value = enabled;
  }
}

class NoticeHost implements NotificationHost {
  final bus = StreamController<NoticeEvent>.broadcast();
  final sent = <(String, String, String)>[];
  bool available = true, fail = false, disposed = false;
  NoticeDelivery delivery = NoticeDelivery.shown;
  Completer<void>? gate;
  int clears = 0, initialized = 0;
  @override
  Stream<NoticeEvent> get events => bus.stream;
  @override
  Future<bool> initialize() async {
    initialized++;
    return available;
  }

  @override
  Future<NoticeDelivery> show(String id, String title, String body) async {
    sent.add((id, title, body));
    await gate?.future;
    if (fail) throw StateError('模拟通知发送失败');
    return delivery;
  }

  @override
  Future<void> clear() async {
    clears++;
  }

  @override
  void dispose() {
    disposed = true;
    unawaited(bus.close());
  }
}

class NoticeHarness {
  final store = NoticeStore();
  final host = NoticeHost();
  late NotificationSettings settings;
  late TransferHistoryRepository history;
  late TransferNotifications notices;
  int seconds = 0;
  Future<void> open({
    bool enabled = true,
    List<TransferRecord> initial = const [],
  }) async {
    store.value = enabled;
    settings = NotificationSettings(store);
    await settings.restore();
    history = TransferHistoryRepository(
      store: MemoryHistoryStore()..saved = initial,
      localTerminalId: clientId,
    );
    await history.restore();
    notices = TransferNotifications(
      history: history,
      settings: settings,
      host: host,
      elapsed: () => Duration(seconds: seconds),
    );
    await notices.start();
  }

  Future<void> close(WidgetTester tester) async {
    // 界面测试的虚拟异步环境需要推进微任务，才能等待完整资源清理链。
    await finish(tester, notices.close());
    await finish(tester, history.close());
  }

  Future<void> enable(WidgetTester tester, bool value) async {
    await finish(tester, settings.setEnabled(value));
  }
}

void main() {
  testWidgets('接收请求与内部副本不通知完成，只有最终保存通知且未知或重复点击不能定位', (tester) async {
    final h = NoticeHarness();
    await h.open();
    try {
      historyStart(h.history)!.finish(TransferResult.received);
      historyStart(
        h.history,
        activity: TransferActivity.stage,
      )!.finish(TransferResult.saved);
      await tester.pump();
      expect(h.host.sent, isEmpty);
      final saved = historyStart(h.history, activity: TransferActivity.save)!
        ..finish(TransferResult.saved);
      await tester.pump();
      expect(h.host.sent.single.$2, '文件已保存');
      h.host.bus.add(const NoticeEvent('不存在的记录', clicked: true));
      await tester.pump();
      expect(h.notices.selection, 0);
      h.host.bus.add(NoticeEvent(saved.record.id, clicked: true));
      await tester.pump();
      expect(h.notices.selectedRecordId, saved.record.id);
      expect(h.notices.selection, 1);
      h.host.bus.add(NoticeEvent(saved.record.id, clicked: true));
      await tester.pump();
      expect(h.notices.selection, 1);
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('重试活动和成功会撤销延后失败，最终失败才提示，重复事件被限频去重', (tester) async {
    final h = NoticeHarness();
    await h.open();
    try {
      historyStart(h.history)!.finish(TransferResult.failed);
      await tester.pump(const Duration(seconds: 1));
      final retry = historyStart(h.history)!;
      await tester.pump(const Duration(seconds: 3));
      expect(h.host.sent, isEmpty);
      retry.finish(TransferResult.failed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(h.host.sent.single.$2, '传输未完成');
      h.seconds = 31;
      historyStart(h.history)!.finish(TransferResult.failed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(h.host.sent, hasLength(1));
      historyStart(
        h.history,
        activity: TransferActivity.save,
      )!.finish(TransferResult.saved);
      await tester.pump();
      expect(h.host.sent, hasLength(2));
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('关闭或保存开关期间不提示，重新开启不回放旧结果，暂停最多提示一次', (tester) async {
    final h = NoticeHarness();
    await h.open(enabled: false);
    try {
      historyStart(
        h.history,
        activity: TransferActivity.save,
      )!.finish(TransferResult.saved);
      await tester.pump();
      await h.enable(tester, true);
      await tester.pump();
      expect(h.host.sent, isEmpty);
      historyStart(
        h.history,
        task: '00000000-0000-4000-8000-000000000088',
      )!.finish(TransferResult.paused);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(h.host.sent.single.$2, '下载已暂停');
      await h.enable(tester, false);
      await tester.pump();
      h.host.bus.add(NoticeEvent(h.host.sent.first.$1, clicked: true));
      await tester.pump();
      expect(h.notices.selection, 0);
      expect(h.host.clears, greaterThan(0));
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('前台跳过或系统拒绝不伪造成功，通知异常不改变已保存的历史结果', (tester) async {
    final h = NoticeHarness();
    await h.open();
    try {
      h.host.delivery = NoticeDelivery.skipped;
      historyStart(
        h.history,
        activity: TransferActivity.save,
      )!.finish(TransferResult.saved);
      await tester.pump();
      expect(h.notices.warning, isNull);
      h.host.fail = true;
      historyStart(
        h.history,
        activity: TransferActivity.save,
      )!.finish(TransferResult.saved);
      await tester.pump();
      expect(h.notices.warning, contains('传输结果不受影响'));
      expect(h.history.records.every((r) => r.isFileSaved), true);
      h.host.bus.add(NoticeEvent(h.host.sent.last.$1, clicked: true));
      await tester.pump();
      expect(h.notices.selection, 0);
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('取消和接收副本成功会撤销旧失败提示，接收成功仍不能掩盖保存失败', (tester) async {
    final h = NoticeHarness();
    await h.open();
    try {
      historyStart(h.history)!.finish(TransferResult.failed);
      await tester.pump();
      historyStart(
        h.history,
        activity: TransferActivity.cancel,
      )!.finish(TransferResult.cancelled);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(h.host.sent, isEmpty);
      historyStart(h.history)!.finish(TransferResult.failed);
      await tester.pump();
      historyStart(
        h.history,
        activity: TransferActivity.stage,
      )!.finish(TransferResult.saved);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(h.host.sent, isEmpty);
      final request = historyStart(h.history)!;
      final saving = historyStart(h.history, activity: TransferActivity.save)!;
      saving.finish(TransferResult.failed, failure: TransferFailure.storage);
      await tester.pump();
      request.finish(TransferResult.received);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(h.host.sent.single.$2, '传输未完成');
      expect(h.host.sent.single.$1, saving.record.id);
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('退出等待通知调用返回并撤回，结束后不再发送暂停通知', (tester) async {
    final h = NoticeHarness();
    await h.open();
    h.host.gate = Completer<void>();
    historyStart(
      h.history,
      activity: TransferActivity.save,
    )!.finish(TransferResult.saved);
    await tester.pump();
    final closing = h.notices.close();
    var ended = false;
    unawaited(closing.then((_) => ended = true));
    await tester.pump();
    expect(ended, false);
    h.host.gate!.complete();
    await tester.pump();
    await finish(tester, closing);
    expect(h.host.disposed, true);
    expect(h.host.clears, greaterThan(0));
    historyStart(h.history)!.finish(TransferResult.paused);
    await tester.pump(const Duration(seconds: 5));
    expect(h.host.sent, hasLength(1));
    await h.close(tester);
  });
}
