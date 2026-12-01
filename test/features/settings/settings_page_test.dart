import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';

void main() {
  testWidgets('改名后更新终端卡片，窗口缩放时布局正常', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 768);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final terminal = TerminalIdentityRepository(
      identity: const TerminalIdentity(
        terminalId: '919108f7-52d1-4320-9bac-f847db4148a8',
        name: '本机',
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      final closing = terminal.close();
      await tester.pump();
      await closing;
    });
    final sharedFiles = SharedFilesRepository();
    final adding = sharedFiles.addAll([
      const SharedFile(
        name: '用于检查窗口布局的很长文件名称.pdf',
        path: '/a.pdf',
        referenceKey: 'a',
        sizeBytes: 100,
      ),
    ]);
    await tester.pump();
    await adding;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: AppShell(
          sharedFilesRepository: sharedFiles,
          terminalRepository: terminal,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '书房电脑');
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(terminal.identity.name, '书房电脑');
    for (final width in [1280.0, 768.0, 621.0, 390.0, 320.0]) {
      tester.view.physicalSize = Size(width, 844);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '窗口宽度为 $width 时的设置页');
      final navigationLabel = find.text('文件共享');
      final navigationButton = find
          .ancestor(of: navigationLabel, matching: find.byType(InkWell))
          .first;
      expect(
        tester.getCenter(navigationLabel).dy,
        closeTo(tester.getCenter(navigationButton).dy, 1),
        reason: '窗口宽度为 $width 时导航文字垂直居中',
      );
      expect(find.text('919108f7-52d1-4320-9bac-f847db4148a8'), findsOneWidget);
    }
    await tester.tap(find.text('文件共享'));
    await tester.pumpAndSettle();
    expect(find.text('书房电脑'), findsOneWidget);
    expect(find.text('用于检查窗口布局的很长文件名称.pdf'), findsOneWidget);
    final renaming = terminal.rename('四十个字以内但足够长的终端名称用于验证终端卡片保持对齐');
    await tester.pump();
    await renaming;
    for (final width in [320.0, 390.0, 768.0, 1280.0]) {
      tester.view.physicalSize = Size(width, 768);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '窗口宽度为 $width 时的文件共享页');
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
