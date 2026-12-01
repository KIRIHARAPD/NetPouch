import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/features/workspace/terminal_selection_view_model.dart';
import 'package:netpouch/features/workspace/widgets/terminal_selector.dart';
import 'package:netpouch/features/workspace/workspace_page.dart';

import 'terminal_selection_test.dart' show peer, peerId, otherId;

void main() {
  testWidgets('桌面同名终端可独立选择，本机固定首位，长列表可滚动', (tester) async {
    final selection = TerminalSelectionViewModel(
      localName: '本机',
      verifiedPeers: [
        peer(),
        peer(id: otherId),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: TerminalSelector(compact: false, selection: selection),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('terminal-$peerId')));
    await tester.pump();
    expect(selection.selectedId, peerId);
    expect(find.byTooltip('同名终端\n$peerId'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('terminal-$otherId')));
    expect(selection.selectedId, otherId);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('terminal-local'))).dx,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('terminal-$peerId'))).dx,
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    selection.dispose();
  });

  testWidgets('移动面板打开期间更新记录，同名选择及记录消失回退同步生效', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final selection = TerminalSelectionViewModel(
      localName: '本机',
      verifiedPeers: [peer()],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.3)),
          child: child!,
        ),
        home: Scaffold(
          body: TerminalSelector(compact: true, selection: selection),
        ),
      ),
    );
    await tester.tap(find.text('切换终端'));
    await tester.pumpAndSettle();
    selection.update(
      localName: '本机',
      verifiedPeers: [
        peer(),
        peer(id: otherId),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('terminal-$otherId')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('terminal-$otherId')));
    await tester.pumpAndSettle();
    expect(selection.selectedId, otherId);
    expect(find.text('切换终端'), findsOneWidget);
    selection.update(localName: '本机', verifiedPeers: []);
    await tester.pumpAndSettle();
    expect(find.text('本机'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    selection.dispose();
  });

  testWidgets('远端页面不显示本机清单，列表刷新回退后本机文件仍保留', (tester) async {
    final files = SharedFilesRepository();
    await files.addAll([
      const SharedFile(
        name: '仅本机.txt',
        path: 'C:/仅本机.txt',
        referenceKey: '本机文件',
        sizeBytes: 1,
      ),
    ]);
    Widget page(List<Peer> peers) => MaterialApp(
      theme: AppTheme.light,
      home: Scaffold(
        body: WorkspacePage(
          sharedFilesRepository: files,
          terminalName: '本机',
          verifiedPeers: peers,
          fetchSharedCatalog: (_, {required expectedTerminalId}) async =>
              SharedCatalog(terminalId: expectedTerminalId, files: []),
        ),
      ),
    );
    await tester.pumpWidget(page([peer()]));
    await tester.tap(find.byKey(const ValueKey('terminal-$peerId')));
    await tester.pumpAndSettle();
    expect(find.text('仅本机.txt'), findsNothing);
    expect(find.text('同名终端的共享'), findsOneWidget);
    expect(find.text('共享文件'), findsNothing);
    await tester.pumpWidget(page([]));
    await tester.pumpAndSettle();
    expect(find.text('仅本机.txt'), findsOneWidget);
    expect(files.files.single.name, '仅本机.txt');
  });
}
