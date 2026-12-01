import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/features/workspace/subscriptions_view_model.dart';

import '../../core/subscriptions/subscriptions_repository_test.dart'
    show MemorySubscriptionsStore;
import 'terminal_selection_test.dart' show peer, peerId, otherId;
import 'remote_files_view_model_test.dart' show catalog;

void main() {
  test('订阅捕获来源和登记版本，重复点击合并且不触发下载', () async {
    final store = MemorySubscriptionsStore()..saving = Completer<void>();
    final repository = SubscriptionsRepository(store: store);
    final clock = DateTime.utc(2026, 11, 30);
    final model = SubscriptionsViewModel(
      repository: repository,
      clock: () => clock,
    );
    final first = model.subscribe(peer(), catalog(peerId).files.single);
    await model.subscribe(peer(id: otherId), catalog(otherId).files.single);
    expect(model.saving, true);
    expect(model.subscriptions, isEmpty);
    store.saving!.complete();
    await first;
    expect(model.subscriptions.single.sourceTerminalId, peerId);
    expect(model.subscriptions.single.createdAt, clock);
    expect(model.subscriptions.single.file.version, otherId);
    expect(model.contains(peerId, peerId), true);
    expect(store.writes, 1);
    model.dispose();
    await repository.close();
  });

  test('保存及取消订阅失败显示中文，保留原清单且下一次可重试', () async {
    final store = MemorySubscriptionsStore()..failSave = true;
    final repository = SubscriptionsRepository(store: store);
    final model = SubscriptionsViewModel(repository: repository);
    await model.subscribe(peer(), catalog(peerId).files.single);
    expect(model.error, '无法保存订阅清单，请重试');
    expect(model.subscriptions, isEmpty);
    store.failSave = false;
    await model.subscribe(peer(), catalog(peerId).files.single);
    expect(model.error, isNull);
    store.failSave = true;
    await model.unsubscribe(model.subscriptions.single);
    expect(model.error, '无法保存订阅清单，请重试');
    expect(model.subscriptions, hasLength(1));
    store.failSave = false;
    await model.unsubscribe(model.subscriptions.single);
    expect(model.subscriptions, isEmpty);
    model.dispose();
    await repository.close();
  });

  test('仓库外部变更通知界面，页面销毁不取消已提交保存', () async {
    final store = MemorySubscriptionsStore()..saving = Completer<void>();
    final repository = SubscriptionsRepository(store: store);
    final model = SubscriptionsViewModel(repository: repository);
    var notices = 0;
    model.addListener(() {
      notices++;
    });
    final saving = model.subscribe(peer(), catalog(peerId).files.single);
    final before = notices;
    model.dispose();
    store.saving!.complete();
    await saving;
    expect(notices, before);
    expect(repository.subscriptions, hasLength(1));
    final nextModel = SubscriptionsViewModel(repository: repository);
    nextModel.addListener(() {
      notices++;
    });
    await repository.remove(peerId, peerId);
    await Future<void>.delayed(Duration.zero);
    expect(notices, greaterThan(before));
    expect(nextModel.subscriptions, isEmpty);
    nextModel.dispose();
    await repository.close();
  });
}
