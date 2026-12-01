import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/storage/subscriptions_json_store.dart';

import '../core/subscriptions/subscriptions_repository_test.dart'
    show subscription, sourceId, secondId, shareId, version;

void main() {
  late Directory directory;
  late File file;
  late SubscriptionsJsonStore store;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'netpouch-subscriptions-',
    );
    file = File('${directory.path}/subscriptions.json');
    store = SubscriptionsJsonStore(file);
  });
  tearDown(() => directory.delete(recursive: true));

  test('首次恢复不创建空文件，保存后重启恢复来源与登记版本', () async {
    final repository = SubscriptionsRepository(store: store);
    await repository.restore();
    expect(await file.exists(), false);
    await repository.add(subscription());
    await repository.close();
    final restarted = SubscriptionsRepository(store: store);
    addTearDown(restarted.close);
    await restarted.restore();
    expect(restarted.subscriptions.single.key, (sourceId, shareId));
    expect(restarted.subscriptions.single.file.version, version);
    await restarted.remove(sourceId, shareId);
    expect(await store.load(), isEmpty);
  });

  test('未知版本、无效 UTF-8、重复或损坏记录拒绝读取且不覆盖原文件', () async {
    final entry = subscription().toJson();
    for (final bytes in [
      [0xff],
      utf8.encode('无效 JSON'),
      utf8.encode(jsonEncode({'version': 2, 'subscriptions': []})),
      utf8.encode(
        jsonEncode({
          'version': 1,
          'subscriptions': [entry, entry],
        }),
      ),
      utf8.encode(
        jsonEncode({
          'version': 1,
          'subscriptions': [
            {...entry, 'file': {}},
          ],
        }),
      ),
    ]) {
      await file.writeAsBytes(bytes);
      await expectLater(store.load(), throwsFormatException);
      expect(await file.readAsBytes(), bytes);
    }
  });

  test('临时文件写入失败保留旧订阅，解除故障后可提交新记录', () async {
    await store.save([subscription()]);
    final before = await file.readAsString();
    final blocker = await Directory('${file.path}.tmp').create();
    await expectLater(
      store.save([subscription(source: secondId)]),
      throwsA(isA<FileSystemException>()),
    );
    expect(await file.readAsString(), before);
    await blocker.delete();
    await store.save([subscription(source: secondId)]);
    expect((await store.load()).single.sourceTerminalId, secondId);
  });

  test('重复写入拒绝覆盖旧文件，超大清单拒绝读取', () async {
    await store.save([subscription()]);
    final before = await file.readAsString();
    await expectLater(
      store.save([subscription(), subscription()]),
      throwsFormatException,
    );
    expect(await file.readAsString(), before);
    await file.writeAsBytes(
      List.filled(SubscriptionsJsonStore.maxBytes + 1, 32),
    );
    await expectLater(store.load(), throwsFormatException);
    expect(await file.length(), SubscriptionsJsonStore.maxBytes + 1);
  });

  test('序列化后超过写入上限时保留旧文件', () async {
    await store.save([subscription()]);
    final before = await file.readAsString();
    final large = List.generate(
      1500,
      (index) => subscription(
        id: '919108f7-52d1-4320-9bac-${index.toRadixString(16).padLeft(12, '0')}',
        name: '中' * 1000,
      ),
    );
    await expectLater(store.save(large), throwsFormatException);
    expect(await file.readAsString(), before);
  });
}
