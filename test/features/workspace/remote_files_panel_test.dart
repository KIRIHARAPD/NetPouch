import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/features/workspace/remote_files_view_model.dart';
import 'package:netpouch/features/workspace/widgets/remote_shared_files_panel.dart';

import 'terminal_selection_test.dart' show peer, peerId;
import 'remote_files_view_model_test.dart' show catalog;

void main() {
  for (final width in [320.0, 900.0]) {
    testWidgets('宽度 $width 时清单加载、失败重试与空列表显示正常', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var pending = Completer<SharedCatalog>();
      final model = RemoteFilesViewModel(
        fetchCatalog: (_, {required expectedTerminalId}) => pending.future,
      );
      final loading = model.show(peer());
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.3)),
            child: child!,
          ),
          home: Scaffold(
            body: RemoteSharedFilesPanel(
              peer: peer(name: '名称很长但仍应正确显示的共享终端'),
              model: model,
            ),
          ),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      pending.completeError(const FormatException('模拟响应无效'));
      await tester.pumpAndSettle();
      await loading;
      expect(find.text('无法读取对方共享清单，请重试'), findsOneWidget);
      expect(find.text('对方暂无共享文件'), findsNothing);
      pending = Completer<SharedCatalog>();
      await tester.tap(find.text('重试'));
      await tester.pump();
      pending.complete(catalog(peerId, name: '名称很长的远端文件用来验证移动端省略.txt'));
      await tester.pumpAndSettle();
      expect(find.text('名称很长的远端文件用来验证移动端省略.txt'), findsOneWidget);
      expect(find.text('42 B'), findsOneWidget);
      pending = Completer<SharedCatalog>();
      await tester.tap(find.byTooltip('刷新共享清单'));
      pending.complete(SharedCatalog(terminalId: peerId, files: []));
      await tester.pumpAndSettle();
      expect(find.text('对方暂无共享文件'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    });
  }
}
