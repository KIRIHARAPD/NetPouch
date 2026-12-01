import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/features/workspace/subscriptions_view_model.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';
import 'package:netpouch/features/workspace/widgets/subscribed_files_list.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';

import '../../app/app_bootstrap_test.dart' show finish;
import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription;
import 'terminal_selection_test.dart' show peer, peerId;
import 'downloads_view_model_test.dart' show PickerStub, DownloadStub;

void main() {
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
