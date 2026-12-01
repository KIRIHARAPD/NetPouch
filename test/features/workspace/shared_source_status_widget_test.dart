import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/features/workspace/workspace_page.dart';

import '../../core/sharing/shared_sources_service_test.dart'
    show service, entry, InspectionStub;
import '../../app/app_bootstrap_test.dart' show finish;

void main() {
  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 时显示检查结果并可手动恢复，不丢失共享记录', (tester) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = SharedFilesRepository();
      await repository.addAll([entry]);
      final stub = InspectionStub()
        ..onInspect = (_) async {
          throw const SourceFileInspectionException(
            SourceFileIssue.unavailable,
          );
        };
      final sources = service(repository, stub);
      await sources.refresh();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.3)),
            child: child!,
          ),
          home: Scaffold(
            body: WorkspacePage(
              sharedFilesRepository: repository,
              terminalName: '本机',
              sharedSources: sources,
            ),
          ),
        ),
      );
      expect(find.text('源文件不可用'), findsOneWidget);
      expect(find.text('原文件.txt'), findsOneWidget);
      stub.onInspect = null;
      await tester.tap(find.byTooltip('检查共享文件'));
      await tester.pumpAndSettle();
      expect(find.text('检查通过'), findsOneWidget);
      expect(find.text('源文件不可用'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await finish(tester, sources.close());
      await finish(tester, repository.close());
    });
  }
}
