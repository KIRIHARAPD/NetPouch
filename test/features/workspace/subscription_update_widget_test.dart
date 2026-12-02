import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/local_copy.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/core/transfer/local_copies_repository.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';
import 'package:netpouch/features/workspace/subscriptions_view_model.dart';
import 'package:netpouch/features/workspace/widgets/subscribed_files_list.dart';
import 'package:netpouch/features/workspace/widgets/subscription_update_dialog.dart';
import 'package:netpouch/platform/local_download_target.dart';

import '../../app/app_bootstrap_test.dart' show finish;
import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription, sourceId, secondId, shareId;
import '../../core/transfer/local_copy_test.dart' show CopyStoreStub, receiptAt;
import 'terminal_selection_test.dart' show peer;

void main() {
  testWidgets('无本地基线时不显示内容一致，关闭不暂缓，取消订阅后弹窗拒绝旧选择', (tester) async {
    final saved = subscription();
    final sources = SubscriptionSourcesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) async => SharedCatalog(
        terminalId: expectedTerminalId,
        files: [
          SharedFileMetadata(
            shareId: shareId,
            name: '新版.txt',
            sizeBytes: 99,
            version: secondId,
          ),
        ],
      ),
    );
    sources.update(
      peers: [peer(id: sourceId)],
      subscriptions: [saved],
    );
    await sources.refresh();
    final downloads = DownloadsViewModel();
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => SubscriptionUpdateDialog(
                    subscription: saved,
                    sources: sources,
                    downloads: downloads,
                  ),
                ),
                child: const Text('打开更新'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开更新'));
      await tester.pumpAndSettle();
      expect(find.text('尚无本地校验基线'), findsOneWidget);
      expect(find.text('本地内容一致'), findsNothing);
      expect(find.text('检查本地文件'), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(sources.isUpdateDeferred(saved), false);
      await tester.tap(find.text('打开更新'));
      await tester.pumpAndSettle();
      sources.update(
        peers: [peer(id: sourceId)],
        subscriptions: [],
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '暂不处理'))
            .onPressed,
        isNull,
      );
      expect(sources.isUpdateDeferred(saved), false);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      sources.dispose();
      await finish(tester, downloads.close());
    }
  });

  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 放大文字时对照新版并检查本地修改，暂不处理保留订阅和文件', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('netpouch-update-preview-'),
      ))!;
      final file = (await tester.runAsync(
        () => File('${directory.path}/本地文件.txt').writeAsString('abd'),
      ))!;
      final saved = subscription();
      final repository = SubscriptionsRepository();
      await repository.add(saved);
      final subscriptions = SubscriptionsViewModel(repository: repository);
      final copies = LocalCopiesRepository(CopyStoreStub());
      await copies.restore();
      await copies.record((
        saved.sourceTerminalId,
        saved.file.shareId,
        saved.file.version,
      ), receiptAt(file.path));
      final downloads = DownloadsViewModel(
        service: FileDownloadService(
          targets: LocalDownloadTargetFactory(),
          localCopies: copies,
        ),
      );
      var requests = 0;
      var revision = secondId;
      Completer<SharedCatalog>? gate;
      final sources = SubscriptionSourcesViewModel(
        fetchCatalog: (_, {required expectedTerminalId}) async {
          requests++;
          return gate?.future ??
              SharedCatalog(
                terminalId: expectedTerminalId,
                files: [
                  SharedFileMetadata(
                    shareId: shareId,
                    name: '新版文件.txt',
                    sizeBytes: 99,
                    version: revision,
                  ),
                ],
              );
        },
      );
      final peers = [peer(id: sourceId)];
      sources.update(peers: peers, subscriptions: [saved]);
      await sources.refresh();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(1.3)),
              child: child!,
            ),
            home: Scaffold(
              body: SubscribedFilesList(
                model: subscriptions,
                peers: peers,
                compact: width < 600,
                sources: sources,
                downloads: downloads,
              ),
            ),
          ),
        );
        expect(find.text('来源有更新'), findsOneWidget);
        final checked = Completer<void>();
        void onChecked() {
          if (downloads.localCopyStatus(saved) == LocalCopyStatus.modified &&
              !checked.isCompleted) {
            checked.complete();
          }
        }

        downloads.addListener(onChecked);
        await tester.tap(find.text('查看更新'));
        await finish(tester, checked.future);
        downloads.removeListener(onChecked);
        await tester.pumpAndSettle();
        expect(requests, 2);
        expect(find.text('来源新版：新版文件.txt'), findsOneWidget);
        expect(find.text('99 B'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('本地已修改'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('暂不处理'));
        await tester.pumpAndSettle();
        expect(find.text('已暂缓更新'), findsOneWidget);
        expect(repository.subscriptions.single, same(saved));
        expect(await tester.runAsync(file.readAsString), 'abd');
        expect(
          copies.latest(sourceId, shareId, saved.file.version)!.sha256Hex,
          receiptAt(file.path).sha256Hex,
        );

        // 再次打开时重读来源；请求未完成或来源已撤销时，旧预览不允许暂缓。
        gate = Completer<SharedCatalog>();
        await tester.tap(find.text('查看更新'));
        await tester.pumpAndSettle();
        expect(find.text('正在确认来源'), findsWidgets);
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '暂不处理'))
              .onPressed,
          isNull,
        );
        gate.complete(SharedCatalog(terminalId: sourceId, files: []));
        await tester.pumpAndSettle();
        expect(find.text('来源已停止共享'), findsWidgets);
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '暂不处理'))
              .onPressed,
          isNull,
        );
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        expect(find.text('已暂缓更新'), findsNothing);
        gate = null;
        revision = shareId;
        await sources.refresh();
        await tester.pumpAndSettle();
        expect(find.text('来源有更新'), findsOneWidget);
        expect(find.text('已暂缓更新'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        if (gate != null && !gate.isCompleted) {
          gate.complete(SharedCatalog(terminalId: sourceId, files: []));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        sources.dispose();
        subscriptions.dispose();
        await finish(tester, downloads.close());
        await repository.close();
        await tester.runAsync(() => directory.delete(recursive: true));
      }
    });
  }
}
