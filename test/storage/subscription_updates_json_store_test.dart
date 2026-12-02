import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/subscription_update.dart';
import 'package:netpouch/core/models/file_replacement.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/subscriptions/subscription_updates_repository.dart';
import 'package:netpouch/storage/subscription_updates_json_store.dart';

import '../core/transfer/file_download_test.dart' show advertised, shareId;
import '../core/transfer/save_completed_test.dart' show savedSubscription;
import '../features/workspace/subscription_update_save_test.dart'
    show UpdateStoreGate, updatedVersion;
import '../platform/windows_file_replacement_test.dart' show contentOf;

void main() {
  late Directory directory;
  late File file;
  late SubscriptionUpdatesJsonStore store;
  late SubscriptionUpdate task;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-update-store-');
    file = File('${directory.path}/data/updates.json');
    store = SubscriptionUpdatesJsonStore(file);
    task = SubscriptionUpdate(
      previous: savedSubscription(),
      file: advertised(revision: updatedVersion),
      destination: File('${directory.path}/新版.txt').absolute.path,
    );
  });
  tearDown(() => directory.delete(recursive: true));

  test('缺失视为初次启动，恢复固定新版、旧登记与用户保存位置', () async {
    expect(await store.load(), isEmpty);
    await store.save([task]);
    final repo = SubscriptionUpdatesRepository(store);
    await repo.restore();
    final restored = repo.find(task.key)!;
    expect(restored.toJson(), task.toJson());
    expect(restored.matches(savedSubscription()), true);
    expect(restored.candidate.file.version, updatedVersion);
    expect(restored.previous.file.version, isNot(updatedVersion));
    await repo.close();
  });

  test('兼容旧版另存意图，保存升级为第二版以避免旧程序忽略覆盖字段', () async {
    await file.parent.create();
    await file.writeAsString(
      jsonEncode({
        'version': 1,
        'updates': [task.toJson()],
      }),
    );
    final loaded = await store.load();
    expect(loaded.single.replacement, isNull);
    await store.save(loaded);
    expect((jsonDecode(await file.readAsString()) as Map)['version'], 2);
    expect((await store.load()).single.toJson(), task.toJson());
  });

  test('覆盖意图保存提交前摘要但不保存许可，非法路径关系和降级记录拒绝恢复', () async {
    final plan = FileReplacement(
      id: updatedVersion,
      target: File('${directory.path}/原文件.txt').absolute.path,
      parent: directory.absolute.path,
    );
    final update = SubscriptionUpdate(
      previous: task.previous,
      file: task.file,
      destination: plan.incoming,
      replacement: plan,
    );
    final repo = SubscriptionUpdatesRepository(store);
    await repo.restore();
    await repo.add(update);
    final content = contentOf('本地文件');
    final approval = ReplacementApproval(
      path: plan.target,
      content: content,
      stamp: SourceFileStamp(
        sizeBytes: content.sizeBytes,
        modifiedAt: DateTime.utc(2026),
        changedAt: DateTime.utc(2026),
      ),
    );
    await repo.beginReplacement(update, approval);
    final restored = (await store.load()).single;
    expect(restored.replacement!.started, true);
    expect(restored.replacement!.previousContent, content);
    expect(restored.toJson().toString(), isNot(contains('stamp')));
    expect(
      () => SubscriptionUpdate.fromJson({
        ...restored.toJson(),
        'destination': task.destination,
      }),
      throwsFormatException,
    );
    expect(
      () => FileReplacement.fromJson({...plan.toJson(), 'started': true}),
      throwsFormatException,
    );
    await file.writeAsString(
      jsonEncode({
        'version': 1,
        'updates': [restored.toJson()],
      }),
    );
    await expectLater(store.load(), throwsFormatException);
    await repo.close();
  });

  test('损坏、未知格式、重复和超量记录拒绝恢复，不自动覆盖', () async {
    await file.parent.create();
    for (final document in [
      '{',
      jsonEncode({'version': 3, 'updates': []}),
      jsonEncode({
        'version': 1,
        'updates': [task.toJson(), task.toJson()],
      }),
      jsonEncode({'version': 1, 'updates': List.filled(9, task.toJson())}),
      jsonEncode({
        'version': 1,
        'updates': [
          {...task.toJson(), 'destination': '../相对位置'},
        ],
      }),
      jsonEncode({
        'version': 1,
        'updates': [
          {...task.toJson(), 'file': advertised().toJson()},
        ],
      }),
      jsonEncode({
        'version': 1,
        'updates': [
          {
            ...task.toJson(),
            'file': {...task.file.toJson(), 'shareId': updatedVersion},
          },
        ],
      }),
      jsonEncode({
        'version': 1,
        'updates': [
          {
            ...task.toJson(),
            'file': {...task.file.toJson(), 'contentSha256': null},
          },
        ],
      }),
    ]) {
      await file.writeAsString(document);
      await expectLater(
        SubscriptionUpdatesRepository(store).restore(),
        throwsFormatException,
      );
      expect(await file.readAsString(), document);
    }
  });

  test('有界读取拒绝超过一 MiB 的任务清单', () async {
    await file.parent.create();
    final writer = await file.open(mode: FileMode.write);
    await writer.truncate(SubscriptionUpdatesJsonStore.maxBytes + 1);
    await writer.close();
    await expectLater(store.load(), throwsFormatException);
    expect(await file.length(), SubscriptionUpdatesJsonStore.maxBytes + 1);
  });

  test('保存失败不发布意图，修复后可重试，旧引用不能撤销新位置', () async {
    final gated = UpdateStoreGate(store)..fail = true;
    final repo = SubscriptionUpdatesRepository(gated);
    await repo.restore();
    await expectLater(repo.add(task), throwsA(isA<FileSystemException>()));
    expect(repo.find(task.key), isNull);
    expect(await store.load(), isEmpty);
    gated.fail = false;
    await repo.add(task);
    final moved = await repo.moveDestination(
      task,
      File('${directory.path}/另一个位置.txt').absolute.path,
    );
    // 旧引用的迟到删除不能撤销已发布的新位置。
    await repo.remove(task);
    expect(repo.find(task.key), same(moved));
    await repo.close();
    await expectLater(repo.remove(moved), throwsStateError);
    expect((await store.load()).single.destination, moved.destination);
    expect((await store.load()).single.downloadKey.$2, shareId);
  });
}
