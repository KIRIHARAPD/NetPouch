import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/features/workspace/subscriptions_view_model.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';
import 'package:netpouch/features/workspace/widgets/subscribed_files_list.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';

import '../../app/app_bootstrap_test.dart' show finish, RealHttpOverrides;
import '../../core/transfer/save_completed_test.dart'
    show SaveHarness, savedSubscription;
import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription;
import 'terminal_selection_test.dart' show peer, peerId;
import 'downloads_view_model_test.dart' show PickerStub, DownloadStub;
import 'download_queue_test.dart' show QueuedService, taskId;

void main() {
  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 时可在下载中添加排队项并单独取消，禁止取消订阅', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final first = subscription(source: peerId, id: taskId(1));
      final second = subscription(source: peerId, id: taskId(2));
      final repository = SubscriptionsRepository();
      await repository.add(first);
      await repository.add(second);
      final subscriptions = SubscriptionsViewModel(repository: repository);
      final sources = SubscriptionSourcesViewModel(
        fetchCatalog: (_, {required expectedTerminalId}) async =>
            SharedCatalog(terminalId: peerId, files: [first.file, second.file]),
      );
      sources.update(peers: [peer()], subscriptions: [first, second]);
      await sources.refresh();
      final gate = Completer<void>();
      final service = QueuedService()..onDownload = (_, _) => gate.future;
      final picker = PickerStub();
      final downloads = DownloadsViewModel(service: service, picker: picker);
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
              peers: [peer()],
              compact: width < 600,
              sources: sources,
              downloads: downloads,
            ),
          ),
        ),
      );
      await tester.tap(
        find.byKey(ValueKey('download-$peerId-${first.file.shareId}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('download-$peerId-${second.file.shareId}')),
      );
      await tester.pumpAndSettle();
      expect(find.text('排队中'), findsOneWidget);
      expect(picker.calls, 1);
      expect(
        tester
            .widget<TextButton>(
              find.byKey(
                ValueKey('unsubscribe-$peerId-${second.file.shareId}'),
              ),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(
        find.byKey(ValueKey('cancel-download-$peerId-${second.file.shareId}')),
      );
      await tester.pumpAndSettle();
      expect(find.text('已取消'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(service.requests, [first.file.shareId]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      sources.dispose();
      subscriptions.dispose();
      await finish(tester, downloads.close());
      await finish(tester, repository.close());
    });
  }

  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 时来源离线仍可另存已校验内容，保存操作布局不溢出', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late SaveHarness h;
      await tester.runAsync(
        () => HttpOverrides.runWithHttpOverrides(() async {
          h = await SaveHarness.start();
          await h.failSaving();
          await h.server.close();
        }, RealHttpOverrides()),
      );
      final saved = savedSubscription();
      final repository = SubscriptionsRepository();
      await repository.add(saved);
      final subscriptions = SubscriptionsViewModel(repository: repository);
      final sources = SubscriptionSourcesViewModel();
      final path = '${h.directory.path}/界面另存.txt';
      final downloads = DownloadsViewModel(
        service: h.service,
        picker: PickerStub()..selected = path,
      );
      final completed = Completer<void>();
      downloads.addListener(() {
        if (downloads.state(saved)?.phase == DownloadPhase.completed &&
            !completed.isCompleted) {
          completed.complete();
        }
      });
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
              peers: const [],
              compact: width < 600,
              sources: sources,
              downloads: downloads,
            ),
          ),
        ),
      );
      expect(find.text('重试保存'), findsOneWidget);
      expect(find.byTooltip('另存为'), findsOneWidget);
      await tester.tap(find.byTooltip('另存为'));
      await finish(tester, completed.future);
      await tester.pumpAndSettle();
      expect(find.text('已下载'), findsOneWidget);
      expect(await tester.runAsync(() => File(path).readAsString()), 'abc');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      sources.dispose();
      subscriptions.dispose();
      await finish(tester, downloads.close());
      await finish(tester, repository.close());
      await tester.runAsync(h.close);
    });
  }

  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 时下载按钮展示真实进度，完成后保留保存位置', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final saved = subscription(source: peerId);
      final repository = SubscriptionsRepository();
      await repository.add(saved);
      final subscriptions = SubscriptionsViewModel(repository: repository);
      final sources = SubscriptionSourcesViewModel(
        fetchCatalog: (_, {required expectedTerminalId}) async =>
            SharedCatalog(terminalId: peerId, files: [saved.file]),
      );
      sources.update(peers: [peer()], subscriptions: [saved]);
      await sources.refresh();
      final gate = Completer<void>();
      final downloads = DownloadsViewModel(
        service: DownloadStub()..onDownload = (_) => gate.future,
        picker: PickerStub(),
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
            body: SubscribedFilesList(
              model: subscriptions,
              peers: [peer()],
              compact: width < 600,
              sources: sources,
              downloads: downloads,
            ),
          ),
        ),
      );
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 3 B'), findsOneWidget);
      expect(find.text('暂停'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('已下载'), findsOneWidget);
      expect(find.byTooltip('用户选择的路径'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      sources.dispose();
      subscriptions.dispose();
      await finish(tester, downloads.close());
      await finish(tester, repository.close());
    });
  }
}
