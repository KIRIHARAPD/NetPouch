import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/file_subscription.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/ports/subscriptions_store.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';

const sourceId = '919108f7-52d1-4320-9bac-f847db4148a8';
const secondId = '919108f7-52d1-4320-9bac-f847db4148a9';
const shareId = '919108f7-52d1-4320-9bac-f847db4148aa';
const version = '919108f7-52d1-4320-9bac-f847db4148ab';

FileSubscription subscription({
  String source = sourceId,
  String id = shareId,
  String name = '文件.txt',
  String revision = version,
}) => FileSubscription(
  sourceTerminalId: source,
  sourceName: '同名来源',
  sourcePlatform: PeerPlatform.ios,
  file: SharedFileMetadata(
    shareId: id,
    name: name,
    sizeBytes: 42,
    version: revision,
  ),
  createdAt: DateTime.utc(2026, 11, 30),
);

class MemorySubscriptionsStore implements SubscriptionsStore {
  List<FileSubscription> saved = [];
  bool failLoad = false;
  bool failSave = false;
  int writes = 0;
  Completer<void>? saving;

  @override
  Future<List<FileSubscription>> load() async {
    if (failLoad) throw const FormatException('模拟订阅清单损坏');
    return [...saved];
  }

  @override
  Future<void> save(List<FileSubscription> subscriptions) async {
    writes++;
    await saving?.future;
    if (failSave) throw const FileSystemException('模拟订阅写入失败');
    saved = [...subscriptions];
  }
}

void main() {
  test('按来源和共享 ID 去重，同名及不同来源的同共享 ID 均独立保留', () async {
    final store = MemorySubscriptionsStore();
    final repository = SubscriptionsRepository(store: store);
    addTearDown(repository.close);
    await Future.wait([
      repository.add(subscription()),
      repository.add(subscription(name: '更名不覆盖原登记')),
      repository.add(subscription(source: secondId)),
      repository.add(subscription(id: secondId)),
    ]);
    expect(repository.subscriptions, hasLength(3));
    expect(repository.subscriptions.first.file.name, '文件.txt');
    expect(store.writes, 3);
    expect(repository.contains(sourceId, shareId), true);
    expect(() => repository.subscriptions.clear(), throwsUnsupportedError);
  });

  test('失败保存不发布未提交记录，后续添加和删除可重试', () async {
    final store = MemorySubscriptionsStore();
    final repository = SubscriptionsRepository(store: store);
    addTearDown(repository.close);
    final snapshots = <List<FileSubscription>>[];
    final listener = repository.changes.listen(snapshots.add);
    addTearDown(listener.cancel);
    await repository.add(subscription());
    store.failSave = true;
    await expectLater(
      repository.add(subscription(source: secondId)),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      repository.remove(sourceId, shareId),
      throwsA(isA<FileSystemException>()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(repository.subscriptions, hasLength(1));
    expect(store.saved, hasLength(1));
    expect(snapshots, hasLength(1));
    store.failSave = false;
    await repository.add(subscription(source: secondId));
    await repository.remove(sourceId, shareId);
    expect(repository.subscriptions.single.sourceTerminalId, secondId);
    expect(snapshots.first.single.sourceTerminalId, sourceId);
  });

  test('恢复失败保留当前快照，重复记录拒绝恢复，修复后可重试', () async {
    final store = MemorySubscriptionsStore();
    final repository = SubscriptionsRepository(store: store);
    addTearDown(repository.close);
    await repository.add(subscription());
    store.failLoad = true;
    await expectLater(repository.restore(), throwsFormatException);
    expect(repository.subscriptions, hasLength(1));
    store.failLoad = false;
    store.saved = [subscription(), subscription()];
    await expectLater(repository.restore(), throwsFormatException);
    expect(repository.subscriptions, hasLength(1));
    store.saved = [subscription(source: secondId)];
    await repository.restore();
    expect(repository.subscriptions.single.sourceTerminalId, secondId);
  });

  test('并发增删按提交顺序保存，不误删其他来源的同 ID 文件', () async {
    final store = MemorySubscriptionsStore();
    final repository = SubscriptionsRepository(store: store);
    addTearDown(repository.close);
    await Future.wait([
      repository.add(subscription()),
      repository.add(subscription(source: secondId)),
      repository.remove(sourceId, shareId),
      repository.remove(sourceId, shareId),
    ]);
    expect(store.saved.single.sourceTerminalId, secondId);
    expect(store.writes, 3);
  });

  test('关闭等待已提交保存，拒绝新操作，不等待暂停的订阅者', () async {
    final store = MemorySubscriptionsStore()..saving = Completer<void>();
    final repository = SubscriptionsRepository(store: store);
    final listener = repository.changes.listen((_) {})..pause();
    final adding = repository.add(subscription());
    var closed = false;
    final closing = repository.close().then((_) {
      closed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(closed, false);
    await expectLater(repository.add(subscription()), throwsStateError);
    await expectLater(repository.restore(), throwsStateError);
    store.saving!.complete();
    await Future.wait([adding, closing]);
    expect(store.saved, hasLength(1));
    listener.resume();
    await listener.cancel();
    await repository.close();
  });

  test('订阅 JSON 保留来源平台和登记版本，不包含地址与下载状态', () {
    final value = subscription();
    final restored = FileSubscription.fromJson(value.toJson());
    expect(restored.key, value.key);
    expect(restored.sourcePlatform, PeerPlatform.ios);
    expect(restored.file.version, version);
    expect(restored.createdAt.isUtc, true);
    expect(restored.toJson().keys, [
      'sourceTerminalId',
      'sourceName',
      'sourcePlatform',
      'file',
      'createdAt',
    ]);
    for (final change in [
      {'sourceTerminalId': '无效 ID'},
      {'sourceName': ''},
      {'sourcePlatform': '不支持的平台'},
      {'createdAt': '2026-02-31T00:00:00.000Z'},
      {'createdAt': '2026-11-30T00:00:00'},
    ]) {
      expect(
        () => FileSubscription.fromJson({...value.toJson(), ...change}),
        throwsFormatException,
      );
    }
  });
}
