import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/transfer/transfer_history_repository.dart';
import 'package:netpouch/storage/transfer_history_json_store.dart';

import '../core/transfer/transfer_history_repository_test.dart'
    show clientId, historyStart;

void main() {
  late Directory directory;
  late File file;
  late TransferHistoryJsonStore store;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'netpouch-history-store-',
    );
    file = File('${directory.path}/history.json');
    store = TransferHistoryJsonStore(file);
  });
  tearDown(() => directory.delete(recursive: true));

  test('缺失时为空历史，写入后恢复完整任务、区段、结果与时间', () async {
    expect(await store.load(), isEmpty);
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final op = historyStart(history)!
      ..requestIssued = true
      ..httpStatus = 206
      ..observedBytes = 3;
    op.finish(TransferResult.received);
    await history.close();
    expect(
      (await store.load()).single.toJson(),
      history.records.single.toJson(),
    );
  });

  test('损坏、未知版本、重复标识、未知状态和错误时间拒绝恢复并保留原文件', () async {
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    historyStart(history)!.finish(TransferResult.received);
    await history.close();
    final record = history.records.single.toJson();
    for (final doc in [
      '{',
      jsonEncode({'version': 2, 'records': []}),
      jsonEncode({
        'version': 1,
        'records': [record, record],
      }),
      ...[
        {'result': '未知状态'},
        {'observedBytes': -1},
        {'startedAt': '2026-12-02T12:00:00+08:00'},
        {'direction': 'outgoing'},
        {'activity': 'request', 'result': 'saved'},
      ].map(
        (change) => jsonEncode({
          'version': 1,
          'records': [
            {...record, ...change},
          ],
        }),
      ),
    ]) {
      await file.writeAsString(doc);
      await expectLater(store.load(), throwsFormatException);
      final broken = TransferHistoryRepository(
        store: store,
        localTerminalId: clientId,
      );
      await broken.restore();
      expect(broken.warning, contains('原记录已保留'));
      await broken.close();
      expect(await file.readAsString(), doc);
    }
  });

  test('读取大小和记录条数都有上限，不读取无限历史', () async {
    final writer = await file.open(mode: FileMode.write);
    await writer.truncate(TransferHistoryJsonStore.maxBytes + 1);
    await writer.close();
    await expectLater(store.load(), throwsFormatException);
    await file.writeAsString(
      jsonEncode({'version': 1, 'records': List.filled(10001, {})}),
    );
    await expectLater(store.load(), throwsFormatException);
  });

  test('临时文件写入失败保留原历史，移除故障后可重新保存', () async {
    await store.save([]);
    await Directory('${file.path}.tmp').create();
    await expectLater(store.save([]), throwsA(isA<FileSystemException>()));
    expect(await store.load(), isEmpty);
    await Directory('${file.path}.tmp').delete();
    await store.save([]);
    expect(await store.load(), isEmpty);
  });
}
