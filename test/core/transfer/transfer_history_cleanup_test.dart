import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/transfer/transfer_history_repository.dart';
import 'package:netpouch/storage/transfer_history_json_store.dart';

import 'transfer_history_repository_test.dart';

void main() {
  test('真实历史清理可持久恢复，保存文件和覆盖备份均不受影响', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-history-cleanup-',
    );
    final file = await File('${directory.path}/保存.txt').writeAsString('abc');
    final backup = await File('${directory.path}/previous')
        .writeAsString('旧文件');
    final store = TransferHistoryJsonStore(
      File('${directory.path}/history.json'),
    );
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    try {
      await history.restore();
      final saved = historyStart(
        history,
        activity: TransferActivity.save,
        path: file.path,
      )!..finish(TransferResult.saved);
      await history.flush();
      expect(await history.removeFinished({saved.record.id}), true);
      await history.close();
      expect(await store.load(), isEmpty);
      expect(await file.readAsString(), 'abc');
      expect(await backup.readAsString(), '旧文件');
    } finally {
      await history.close();
      await directory.delete(recursive: true);
    }
  });
  test('确认快照仅清理原有已结束条目，保留活动、后来新增及后来结束的记录', () async {
    final store = MemoryHistoryStore();
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final old = historyStart(history)!..finish(TransferResult.received);
    final active = historyStart(history)!;
    final ids = {old.record.id, active.record.id};
    // 页面只把确认前已经结束的条目交给仓库，仓库另外拒绝活动条目。
    final clearing = history.removeFinished(ids);
    active.finish(TransferResult.paused);
    final later = historyStart(history)!..finish(TransferResult.received);
    expect(await clearing, true);
    await history.flush();
    expect(history.records.map((r) => r.id).toSet(), {
      active.record.id,
      later.record.id,
    });
    expect(store.saved.map((r) => r.id).toSet(), {
      active.record.id,
      later.record.id,
    });
    expect(store.maximumConcurrent, 1);
    await history.close();
  });

  test('清理保存失败时保留原记录，修复后普通补写不会暗中重试删除', () async {
    final store = MemoryHistoryStore();
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final entry = historyStart(history)!..finish(TransferResult.received);
    await history.flush();
    store.failSave = true;
    expect(await history.removeFinished({entry.record.id}), false);
    expect(history.records, hasLength(1));
    expect(history.warning, contains('保存失败'));
    store.failSave = false;
    await history.flush();
    expect(store.saved, hasLength(1));
    expect(history.warning, isNull);
    expect(await history.removeFinished({entry.record.id}), true);
    await history.close();
    final restored = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await restored.restore();
    expect(restored.records, isEmpty);
    await restored.close();
  });

  test('满额后显式清理释放容量，不清理活动条目；关闭等待串行清理完成', () async {
    final store = MemoryHistoryStore();
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
      maxRecords: 2,
    );
    await history.restore();
    final old = historyStart(history)!..finish(TransferResult.received);
    final active = historyStart(history)!;
    await history.flush();
    expect(historyStart(history), isNull);
    store.gate = Completer<void>();
    final clearing = history.removeFinished({old.record.id, active.record.id});
    expect(history.records, hasLength(2));
    final closed = history.close();
    var ended = false;
    unawaited(closed.then((_) => ended = true));
    await Future<void>.delayed(Duration.zero);
    expect(ended, false);
    store.gate!.complete();
    expect(await clearing, true);
    await closed;
    expect(history.records.single.id, active.record.id);
    final restored = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
      maxRecords: 2,
    );
    await restored.restore();
    expect(restored.warning, isNull);
    expect(historyStart(restored), isNotNull);
    await restored.close();
  });

  test('损坏历史禁止清理，不用空历史覆盖原文件', () async {
    final store = MemoryHistoryStore()..failLoad = true;
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    expect(await history.removeFinished({'未知记录'}), false);
    expect(store.writes, 0);
    await history.close();
  });
}
