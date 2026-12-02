import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/ports/transfer_history_store.dart';
import 'package:netpouch/core/transfer/transfer_history_repository.dart';

import 'file_download_test.dart' show terminalId, shareId, version;

const clientId = '00000000-0000-4000-8000-000000000099';
const historyTaskId = '00000000-0000-4000-8000-000000000098';

/// 延迟及写入故障只作用于历史，不接触接收文件或下载检查点。
class MemoryHistoryStore implements TransferHistoryStore {
  List<TransferRecord> saved = [];
  bool failLoad = false, failSave = false;
  Completer<void>? gate;
  final entered = Completer<void>();
  int writes = 0, concurrent = 0, maximumConcurrent = 0;
  @override
  Future<List<TransferRecord>> load() async {
    if (failLoad) throw const FormatException('模拟历史损坏');
    return [...saved];
  }

  @override
  Future<void> save(List<TransferRecord> records) async {
    writes++;
    concurrent++;
    if (concurrent > maximumConcurrent) maximumConcurrent = concurrent;
    if (!entered.isCompleted) entered.complete();
    try {
      await gate?.future;
      if (failSave) throw const FileSystemException('模拟历史写入失败');
      saved = [...records];
    } finally {
      concurrent--;
    }
  }
}

HistoryOperation? historyStart(
  TransferHistoryRepository repository, {
  TransferActivity activity = TransferActivity.request,
  String task = historyTaskId,
  String provider = terminalId,
  String? path,
}) => repository.start(
  taskId: task,
  providerId: provider,
  requesterId: clientId,
  shareId: shareId,
  version: version,
  name: '文件.txt',
  fileSize: 3,
  direction: TransferDirection.incoming,
  activity: activity,
  localPath: path,
);

void main() {
  test('区段接收和接收副本不冒充整文件保存，只有实际保存动作标记本机成功', () async {
    final store = MemoryHistoryStore();
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final request = historyStart(history)!
      ..requestIssued = true
      ..observedBytes = 2;
    request.finish(TransferResult.received);
    historyStart(
      history,
      activity: TransferActivity.stage,
    )!.finish(TransferResult.saved);
    historyStart(
      history,
      activity: TransferActivity.save,
    )!.finish(TransferResult.saved);
    await history.flush();
    expect(store.saved.where((r) => r.isFileSaved).length, 1);
    expect(store.saved.map((r) => r.observedBytes), [2, 0, 0]);
    expect(store.saved.first.countersComplete, true);
    expect(store.saved.first.finishedAt!.isUtc, true);
    expect(store.saved.first.elapsedMicros, greaterThanOrEqualTo(0));
    expect(() => history.records.clear(), throwsUnsupportedError);
    await history.close();
  });

  test('历史写入失败保留内存记录，修复后刷新成功且不重复追加结束', () async {
    final store = MemoryHistoryStore()..failSave = true;
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final request = historyStart(history)!;
    request
      ..requestIssued = true
      ..observedBytes = 3;
    request.finish(TransferResult.received);
    request.finish(TransferResult.failed);
    await history.flush();
    expect(history.warning, contains('保存失败'));
    expect(history.hasUnsavedChanges, true);
    expect(history.records.single.result, TransferResult.received);
    store.failSave = false;
    await history.flush();
    expect(history.warning, isNull);
    expect(history.hasUnsavedChanges, false);
    expect(store.saved.single.observedBytes, 3);
    await history.close();
  });

  test('写入阻塞时接收新状态但不堆叠写入，上限不删旧记录且已接收记录仍可结束', () async {
    final store = MemoryHistoryStore()..gate = Completer<void>();
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
      maxRecords: 2,
    );
    await history.restore();
    final first = historyStart(history)!;
    await store.entered.future;
    final second = historyStart(history)!;
    expect(historyStart(history), isNull);
    first.finish(TransferResult.received);
    second.finish(TransferResult.paused);
    expect(history.records.length, 2);
    expect(history.warning, contains('容量上限'));
    expect(store.maximumConcurrent, 1);
    var closed = false;
    final closing = history.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, false);
    expect(historyStart(history), isNull);
    store.gate!.complete();
    await closing;
    expect(store.saved.map((r) => r.result), [
      TransferResult.received,
      TransferResult.paused,
    ]);
    expect(store.maximumConcurrent, 1);
    expect(store.writes, lessThanOrEqualTo(2));
  });

  test('字节容量也阻止新增，不因为文件名较长突破内存与存储预算', () async {
    final history = TransferHistoryRepository(
      store: MemoryHistoryStore(),
      localTerminalId: clientId,
      maxBytes: 4096,
    );
    await history.restore();
    var accepted = 0;
    for (var i = 0; i < 10; i++) {
      final entry = historyStart(history);
      if (entry != null) {
        entry.finish(TransferResult.received);
        accepted++;
      }
    }
    expect(accepted, inInclusiveRange(1, 3));
    expect(history.records.length, accepted);
    expect(history.warning, contains('容量上限'));
    await history.close();
  });

  test('重启恢复进行中记录为结束未知，不虚构结束时间、精确字节数或文件成功', () async {
    final store = MemoryHistoryStore();
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    historyStart(history);
    await history.flush();
    await history.close();
    final restored = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await restored.restore();
    expect(restored.records.single.result, TransferResult.interrupted);
    expect(restored.records.single.finishedAt, isNull);
    expect(restored.records.single.countersComplete, false);
    expect(restored.records.single.isFileSaved, false);
    await restored.close();
  });

  test('损坏或属于其他终端的历史只读保留，不用空快照覆盖', () async {
    final store = MemoryHistoryStore()..failLoad = true;
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    expect(historyStart(history), isNull);
    expect(history.warning, contains('原记录已保留'));
    await history.close();
    expect(store.writes, 0);
    store.failLoad = false;
    final healthy = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await healthy.restore();
    historyStart(healthy)!.finish(TransferResult.received);
    await healthy.close();
    final writes = store.writes;
    final foreign = TransferHistoryRepository(
      store: store,
      localTerminalId: terminalId,
    );
    await foreign.restore();
    expect(foreign.warning, contains('原记录已保留'));
    await foreign.close();
    expect(store.writes, writes);
    expect(store.saved.single.localTerminalId, clientId);
  });

  test('位置登记重试只补记一次，但不同提供方的同名标识不能相互去重', () async {
    final history = TransferHistoryRepository(
      store: MemoryHistoryStore(),
      localTerminalId: clientId,
    );
    await history.restore();
    void note(String provider) => history.note(
      taskId: historyTaskId,
      providerId: provider,
      shareId: shareId,
      version: version,
      name: '文件.txt',
      fileSize: 3,
      activity: TransferActivity.relocate,
      result: TransferResult.saved,
      localPath: '本机位置',
    );
    note(terminalId);
    note(terminalId);
    note(shareId);
    expect(history.records.length, 2);
    await history.close();
  });

  test('系统时钟回拨保留实际 UTC 时间，耗时仍用单调计时器而不是相减', () async {
    var clock = DateTime.utc(2026, 12, 2);
    final history = TransferHistoryRepository(
      store: MemoryHistoryStore(),
      localTerminalId: clientId,
      clock: () => clock,
    );
    await history.restore();
    final operation = historyStart(history)!;
    clock = DateTime.utc(2026, 12, 1);
    operation.finish(TransferResult.received);
    expect(
      history.records.single.finishedAt!.isBefore(
        history.records.single.startedAt,
      ),
      true,
    );
    expect(history.records.single.elapsedMicros, greaterThanOrEqualTo(0));
    expect(
      TransferRecord.fromJson(history.records.single.toJson()).startedAt,
      DateTime.utc(2026, 12, 2),
    );
    await history.close();
  });
}
