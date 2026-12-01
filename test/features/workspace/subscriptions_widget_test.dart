import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/features/workspace/workspace_page.dart';

import '../../core/subscriptions/subscriptions_repository_test.dart'
    show MemorySubscriptionsStore;
import 'terminal_selection_test.dart' show peer, peerId, otherId;
import 'remote_files_view_model_test.dart' show catalog;

void main() {
  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 时订阅可返回本机查看，来源消失不删除且取消可恢复按钮', (tester) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = SubscriptionsRepository();
      final files = SharedFilesRepository();
      Widget page(List<Peer> peers) => MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.3)),
          child: child!,
        ),
        home: Scaffold(
          body: WorkspacePage(
            sharedFilesRepository: files,
            terminalName: '本机',
            verifiedPeers: peers,
            subscriptionsRepository: repository,
            fetchSharedCatalog: (_, {required expectedTerminalId}) async =>
                catalog(expectedTerminalId),
          ),
        ),
      );
      Future<void> select(String id) async {
        if (width <= 620) {
          await tester.tap(find.text('切换终端'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byKey(ValueKey('terminal-$id')));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(page([peer()]));
      await select(peerId);
      await tester.tap(find.text('订阅'));
      await tester.pumpAndSettle();
      expect(find.text('已订阅'), findsOneWidget);
      expect(repository.subscriptions, hasLength(1));
      await select('local');
      await tester.tap(find.text('我订阅的'));
      await tester.pumpAndSettle();
      expect(find.text('远端文件.txt'), findsOneWidget);
      expect(find.text('未下载'), findsOneWidget);
      expect(find.text('来源暂不可用'), findsNothing);
      await tester.pumpWidget(page([]));
      await tester.pumpAndSettle();
      expect(find.text('来源暂不可用'), findsOneWidget);
      expect(repository.subscriptions, hasLength(1));
      await tester.pumpWidget(page([peer(name: '改名后的来源')]));
      await tester.pumpAndSettle();
      expect(find.text('改名后的来源 · 42 B'), findsOneWidget);
      expect(find.text('来源暂不可用'), findsNothing);
      await tester.tap(find.text('取消订阅'));
      await tester.pumpAndSettle();
      expect(find.text('暂无订阅文件'), findsOneWidget);
      await select(peerId);
      expect(find.text('订阅'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await repository.close();
    });
  }

  testWidgets('保存失败保留订阅按钮，重试成功且远端切换不会串用订阅状态', (tester) async {
    final store = MemorySubscriptionsStore()..failSave = true;
    final repository = SubscriptionsRepository(store: store);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: WorkspacePage(
            sharedFilesRepository: SharedFilesRepository(),
            terminalName: '本机',
            verifiedPeers: [
              peer(),
              peer(id: otherId),
            ],
            subscriptionsRepository: repository,
            fetchSharedCatalog: (_, {required expectedTerminalId}) async =>
                catalog(expectedTerminalId),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('terminal-$peerId')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('订阅'));
    await tester.pumpAndSettle();
    expect(find.text('无法保存订阅清单，请重试'), findsOneWidget);
    expect(repository.subscriptions, isEmpty);
    store.failSave = false;
    await tester.tap(find.text('订阅'));
    await tester.pumpAndSettle();
    expect(find.text('已订阅'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('terminal-$otherId')));
    await tester.pumpAndSettle();
    expect(find.text('订阅'), findsOneWidget);
    await tester.tap(find.text('订阅'));
    await tester.pumpAndSettle();
    expect(repository.subscriptions, hasLength(2));
    expect(repository.subscriptions.map((s) => s.sourceTerminalId), [
      peerId,
      otherId,
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await repository.close();
  });

  testWidgets('切换终端及销毁页面不取消已提交订阅，迟到完成仍属于原来源', (tester) async {
    final store = MemorySubscriptionsStore()..saving = Completer<void>();
    final repository = SubscriptionsRepository(store: store);
    final files = SharedFilesRepository();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: WorkspacePage(
            sharedFilesRepository: files,
            terminalName: '本机',
            verifiedPeers: [
              peer(),
              peer(id: otherId),
            ],
            subscriptionsRepository: repository,
            fetchSharedCatalog: (_, {required expectedTerminalId}) async =>
                catalog(expectedTerminalId),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('terminal-$peerId')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('订阅'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('terminal-$otherId')));
    await tester.pumpAndSettle();
    expect(repository.subscriptions, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    store.saving!.complete();
    final closing = repository.close();
    await tester.pump();
    await closing;
    expect(repository.subscriptions.single.sourceTerminalId, peerId);
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新来源区分停止共享和版本变化，保留原订阅版本', (tester) async {
    final repository = SubscriptionsRepository();
    final files = SharedFilesRepository();
    var state = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: WorkspacePage(
            sharedFilesRepository: files,
            terminalName: '本机',
            verifiedPeers: [peer()],
            subscriptionsRepository: repository,
            fetchSharedCatalog: (_, {required expectedTerminalId}) async =>
                state == 1
                ? SharedCatalog(terminalId: expectedTerminalId, files: [])
                : SharedCatalog(
                    terminalId: expectedTerminalId,
                    files: [
                      SharedFileMetadata(
                        shareId: peerId,
                        name: '远端文件.txt',
                        sizeBytes: 42,
                        version: state == 2 ? peerId : otherId,
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('terminal-$peerId')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('订阅'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('terminal-local')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我订阅的'));
    await tester.pumpAndSettle();
    state = 1;
    await tester.tap(find.byTooltip('刷新订阅来源'));
    await tester.pumpAndSettle();
    expect(find.text('来源已停止共享'), findsOneWidget);
    expect(repository.subscriptions, hasLength(1));
    state = 2;
    await tester.tap(find.byTooltip('刷新订阅来源'));
    await tester.pumpAndSettle();
    expect(find.text('来源有更新'), findsOneWidget);
    expect(repository.subscriptions.single.file.version, otherId);
    expect(find.text('未下载'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await repository.close();
  });
}
