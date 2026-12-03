import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/transfer/transfer_history_repository.dart';
import 'package:netpouch/features/settings/transfer_history_view_model.dart';

import '../../core/transfer/file_download_test.dart'
    show terminalId, shareId, version;
import '../../core/transfer/transfer_history_repository_test.dart';

/// 固定时间和独立本机记录，验证筛选、稳定排序及边界，不依赖 UI 文本位置。
TransferRecord historyRow(
  int i, {
  TransferDirection direction = TransferDirection.incoming,
  TransferResult result = TransferResult.received,
}) => TransferRecord(
  id: '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
  taskId: historyTaskId,
  localTerminalId: clientId,
  providerId: direction == TransferDirection.incoming ? terminalId : clientId,
  requesterId: direction == TransferDirection.incoming ? clientId : null,
  shareId: shareId,
  version: version,
  name: '文件$i.txt',
  fileSize: 3,
  direction: direction,
  activity: TransferActivity.request,
  startedAt: DateTime.utc(2026, 12, 3, 0, 0, i),
  result: result,
  observedBytes: 3,
  countersComplete: result != TransferResult.active,
);

void main() {
  test('按时间倒序分页，切换方向回到首页，发送者未知不会被猜测', () async {
    final store = MemoryHistoryStore()
      ..saved = [
        for (var i = 1; i <= 24; i++)
          historyRow(
            i,
            direction: i.isEven
                ? TransferDirection.incoming
                : TransferDirection.outgoing,
            result: i.isEven ? TransferResult.received : TransferResult.sent,
          ),
      ];
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final model = TransferHistoryViewModel(history);
    expect(model.total, 24);
    expect(model.visible, hasLength(10));
    expect(model.visible.first.name, '文件24.txt');
    model.move(2);
    expect(model.visible, hasLength(4));
    model.select(HistoryFilter.outgoing);
    expect(model.page, 0);
    expect(model.total, 12);
    expect(model.pageCount, 2);
    expect(model.visible.every((r) => r.requesterId == null), true);
    model.move(99);
    expect(model.page, 1);
    expect(model.visible, hasLength(2));
    model.dispose();
    await history.close();
  });

  test('实时新增与结束会刷新查询，清理末页后校正页码，活动记录不会加入确认快照', () async {
    final store = MemoryHistoryStore()
      ..saved = [for (var i = 1; i <= 11; i++) historyRow(i)];
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final model = TransferHistoryViewModel(history)..move(1);
    final active = historyStart(history)!;
    await Future<void>.delayed(Duration.zero);
    expect(model.total, 12);
    expect(model.clearableIds, hasLength(11));
    expect(model.clearableIds, isNot(contains(active.record.id)));
    await model.clear(model.clearableIds);
    expect(model.page, 0);
    expect(model.total, 1);
    active.finish(TransferResult.paused);
    await Future<void>.delayed(Duration.zero);
    expect(model.clearableIds, {active.record.id});
    model.dispose();
    await history.close();
  });

  test('清理失败显示中文错误，销毁页面不打断仓库已接受的保存', () async {
    final store = MemoryHistoryStore()..saved = [historyRow(1)];
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    final model = TransferHistoryViewModel(history);
    store.failSave = true;
    await model.clear(model.clearableIds);
    expect(model.error, contains('原记录已保留'));
    expect(model.total, 1);
    store.failSave = false;
    final clearing = model.clear(model.clearableIds);
    model.dispose();
    await clearing;
    await history.close();
    expect(store.saved, isEmpty);
  });
}
