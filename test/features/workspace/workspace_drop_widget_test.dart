import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/features/workspace/widgets/desktop_file_drop_area.dart';
import 'package:netpouch/features/workspace/workspace_page.dart';
import 'package:netpouch/platform/file_selection_service.dart';

class DroppedFiles extends FileSelectionService {
  @override
  Future<List<SharedFile>> readFiles(Iterable<String> paths) async {
    expect(paths, ['C:/拖入的文件.txt']);
    return [
      const SharedFile(
        name: '拖入的文件.txt',
        path: 'C:/拖入的文件.txt',
        referenceKey: 'drop-file',
        sizeBytes: 6,
      ),
    ];
  }

  @override
  Future<List<SharedFile>> selectFiles() => throw StateError('拖放不应打开文件选择器');
}

DropEventDetails position() =>
    DropEventDetails(localPosition: Offset.zero, globalPosition: Offset.zero);
DropDoneDetails dropped(List<DropItem> files) => DropDoneDetails(
  files: files,
  localPosition: Offset.zero,
  globalPosition: Offset.zero,
);

void main() {
  testWidgets('拖入区域立即从订阅切到共享，退出拖放后清除提示且不添加文件', (tester) async {
    final repository = SharedFilesRepository();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: WorkspacePage(
            sharedFilesRepository: repository,
            terminalName: '本机',
          ),
        ),
      ),
    );
    await tester.tap(find.text('我订阅的'));
    await tester.pump();
    expect(find.text('暂无订阅文件'), findsOneWidget);
    var target = tester.widget<DropTarget>(find.byType(DropTarget));
    target.onDragEntered!(position());
    await tester.pump();
    expect(find.text('暂无共享文件'), findsOneWidget);
    expect(find.text('松开鼠标即可共享文件'), findsOneWidget);
    expect(repository.files, isEmpty);
    target = tester.widget<DropTarget>(find.byType(DropTarget));
    target.onDragExited!(position());
    await tester.pump();
    expect(find.text('松开鼠标即可共享文件'), findsNothing);
    expect(repository.files, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('放下本机文件后加入共享清单并显示文件名', (tester) async {
    final repository = SharedFilesRepository();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: WorkspacePage(
            sharedFilesRepository: repository,
            terminalName: '本机',
            fileSelectionService: DroppedFiles(),
          ),
        ),
      ),
    );
    await tester.tap(find.text('我订阅的'));
    await tester.pump();
    final area = tester.widget<DesktopFileDropArea>(
      find.byType(DesktopFileDropArea),
    );
    final adding = area.onFilesDropped(['C:/拖入的文件.txt']);
    await tester.pumpAndSettle();
    await adding;
    expect(repository.files.single.name, '拖入的文件.txt');
    expect(find.text('拖入的文件.txt'), findsOneWidget);
    expect(find.text('暂无订阅文件'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('隐藏页面或弹窗在前时禁用拖放区域', (tester) async {
    final repository = SharedFilesRepository();
    Widget page(bool active) => MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(
        body: WorkspacePage(
          sharedFilesRepository: repository,
          terminalName: '本机',
          isActive: active,
        ),
      ),
    );
    await tester.pumpWidget(page(false));
    expect(tester.widget<DropTarget>(find.byType(DropTarget)).enable, false);
    await tester.pumpWidget(page(true));
    expect(tester.widget<DropTarget>(find.byType(DropTarget)).enable, true);
    final context = tester.element(find.byType(WorkspacePage));
    showDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(title: Text('测试弹窗')),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<DropTarget>(find.byType(DropTarget, skipOffstage: false))
          .enable,
      false,
    );
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(tester.widget<DropTarget>(find.byType(DropTarget)).enable, true);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('插件回调传入路径，拒绝文件夹及临时副本，并在禁用时停止接收', (tester) async {
    final paths = <List<String>>[];
    final errors = <String>[];
    Widget area(bool enabled) => MaterialApp(
      home: Scaffold(
        body: DesktopFileDropArea(
          enabled: enabled,
          onEntered: () {},
          onFilesDropped: (files) async => paths.add(files),
          onRejected: errors.add,
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pumpWidget(area(true));
    var target = tester.widget<DropTarget>(find.byType(DropTarget));
    target.onDragDone!(dropped([DropItemFile('C:/文件.txt')]));
    await tester.pump();
    expect(paths.single, ['C:/文件.txt']);
    for (final item in [
      DropItemDirectory('C:/目录', []),
      DropItemFile('C:/临时.txt', fromPromise: true),
    ]) {
      target.onDragDone!(dropped([item]));
    }
    await tester.pump();
    expect(paths, hasLength(1));
    expect(errors, ['请拖入本机普通文件，暂不支持文件夹或临时文件', '请拖入本机普通文件，暂不支持文件夹或临时文件']);
    target.onDragEntered!(position());
    await tester.pump();
    await tester.pumpWidget(area(false));
    target = tester.widget<DropTarget>(find.byType(DropTarget));
    expect(target.enable, false);
    expect(find.text('松开鼠标即可共享文件'), findsNothing);
    target.onDragDone!(dropped([DropItemFile('C:/忽略.txt')]));
    expect(paths, hasLength(1));
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
