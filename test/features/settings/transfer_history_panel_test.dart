import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';
import 'package:netpouch/core/transfer/transfer_history_repository.dart';
import 'package:netpouch/features/settings/settings_page.dart';
import 'package:netpouch/features/settings/transfer_history_panel.dart';

import '../../core/transfer/transfer_history_repository_test.dart';
import 'transfer_history_view_model_test.dart' show historyRow;

void main() {
  Future<TransferHistoryRepository> open(MemoryHistoryStore store) async {
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
    );
    await history.restore();
    addTearDown(history.close);
    return history;
  }

  Future<void> mount(
    WidgetTester tester,
    TransferHistoryRepository history,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: SingleChildScrollView(
            child: TransferHistoryPanel(repository: history),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('筛选分页并展开详情，未知身份和发送结果按真实含义展示', (tester) async {
    final history = await open(
      MemoryHistoryStore()
        ..saved = [
          for (var i = 1; i <= 12; i++)
            historyRow(
              i,
              direction: TransferDirection.outgoing,
              result: TransferResult.sent,
            ),
          historyRow(13),
        ],
    );
    await mount(tester, history);
    await tap(tester, find.text('发送'));
    expect(find.text('12 条'), findsOneWidget);
    expect(find.text('文件13.txt'), findsNothing);
    await tap(tester, find.byTooltip('下一页'));
    expect(find.text('第 2 / 2 页'), findsOneWidget);
    await tap(tester, find.text('文件1.txt'));
    expect(find.text('未知（旧端或未提供有效身份）'), findsOneWidget);
    expect(find.text('发送量按交给连接的数据统计，发送结束不代表对方已保存。'), findsOneWidget);
    expect(find.text('任务 ID'), findsOneWidget);
    expect(find.text('数据已发送'), findsOneWidget);
    await tap(tester, find.text('接收'));
    expect(find.text('第 1 / 1 页'), findsOneWidget);
    expect(find.text('文件13.txt'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('清理可取消且按确认快照及方向处理，保留活动任务与弹窗期间新增的记录', (tester) async {
    final history = await open(
      MemoryHistoryStore()
        ..saved = [
          historyRow(1),
          historyRow(
            2,
            direction: TransferDirection.outgoing,
            result: TransferResult.sent,
          ),
        ],
    );
    final active = historyStart(history)!;
    await mount(tester, history);
    await tap(tester, find.text('接收'));
    await tap(tester, find.text('清理已结束记录'));
    expect(find.textContaining('1 条已结束记录'), findsOneWidget);
    await tap(tester, find.text('取消'));
    expect(history.records, hasLength(3));
    await tap(tester, find.text('清理已结束记录'));
    active.finish(TransferResult.paused);
    final later = historyStart(history)!..finish(TransferResult.received);
    await tester.pumpAndSettle();
    await tap(tester, find.text('确认清理'));
    expect(history.records.map((r) => r.id).toSet(), {
      historyRow(2).id,
      active.record.id,
      later.record.id,
    });
    expect(find.text('2 条'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('历史写入失败可重试，清理失败保留条目并提示，损坏文件禁用清理', (tester) async {
    final store = MemoryHistoryStore()..saved = [historyRow(1)];
    final history = await open(store);
    await mount(tester, history);
    store.failSave = true;
    await tap(tester, find.text('清理已结束记录'));
    await tap(tester, find.text('确认清理'));
    expect(find.text('清理失败，原记录已保留，请重试'), findsOneWidget);
    expect(find.textContaining('传输历史保存失败'), findsOneWidget);
    expect(find.text('文件1.txt'), findsOneWidget);
    store.failSave = false;
    await tap(tester, find.text('重试保存历史'));
    expect(find.textContaining('传输历史保存失败'), findsNothing);
    expect(store.saved, hasLength(1));
    final corrupt = await open(MemoryHistoryStore()..failLoad = true);
    await mount(tester, corrupt);
    expect(find.textContaining('无法读取传输历史'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '清理已结束记录'))
          .onPressed,
      isNull,
    );
    expect(find.text('历史暂不可用'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('容量满时展示保留规则与告警，显式清理后恢复新增而不自动删除', (tester) async {
    final store = MemoryHistoryStore()..saved = [historyRow(1)];
    final history = TransferHistoryRepository(
      store: store,
      localTerminalId: clientId,
      maxRecords: 1,
    );
    await history.restore();
    addTearDown(history.close);
    await mount(tester, history);
    expect(find.textContaining('传输历史已达容量上限'), findsOneWidget);
    expect(historyStart(history), isNull);
    await tap(tester, find.byTooltip('历史保留规则'));
    expect(find.textContaining('不自动删除旧记录'), findsOneWidget);
    await tap(tester, find.text('关闭'));
    await tap(tester, find.text('清理已结束记录'));
    await tap(tester, find.text('确认清理'));
    expect(store.saved, isEmpty);
    expect(find.textContaining('传输历史已达容量上限'), findsNothing);
    expect(historyStart(history), isNotNull);
    await tester.pumpAndSettle();
    expect(find.text('1 条'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 放大文字时设置页、长字段详情和清理确认无溢出', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryHistoryStore()
        ..saved = [
          TransferRecord.fromJson({
            ...historyRow(1).toJson(),
            'name': '${'长文件名' * 30}.txt',
            'activity': 'save',
            'result': 'saved',
            'localPath': 'C:/${'很长的目录名称/' * 30}文件.txt',
          }),
        ];
      final history = await open(store);
      final terminal = TerminalIdentityRepository(
        identity: const TerminalIdentity(terminalId: clientId, name: '本机'),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        final closing = terminal.close();
        await tester.pump();
        await closing;
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.8)),
            child: child!,
          ),
          home: Scaffold(
            body: SettingsPage(terminalRepository: terminal, history: history),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text(store.saved.single.name));
      await tester.ensureVisible(find.text('本机位置'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tap(tester, find.text('清理已结束记录'));
      expect(find.text('清理传输历史？'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, find.text('取消'));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
