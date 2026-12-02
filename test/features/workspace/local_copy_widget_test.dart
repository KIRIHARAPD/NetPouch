import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/local_copy.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/core/transfer/local_copies_repository.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';
import 'package:netpouch/features/workspace/subscriptions_view_model.dart';
import 'package:netpouch/features/workspace/widgets/subscribed_files_list.dart';
import 'package:netpouch/platform/local_download_target.dart';

import '../../app/app_bootstrap_test.dart' show finish;
import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription;
import '../../core/transfer/local_copy_test.dart' show CopyStoreStub, receiptAt;

void main() {
  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 放大文字时可离线检查本地副本，修改和删除提示无溢出', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('netpouch-copy-widget-'),
      ))!;
      final file = (await tester.runAsync(
        () => File('${directory.path}/文件.txt').writeAsString('abd'),
      ))!;
      final sub = subscription();
      final copies = LocalCopiesRepository(CopyStoreStub());
      await copies.restore();
      await copies.record((
        sub.sourceTerminalId,
        sub.file.shareId,
        sub.file.version,
      ), receiptAt(file.path));
      final repository = SubscriptionsRepository();
      await repository.add(sub);
      final subscriptions = SubscriptionsViewModel(repository: repository);
      final sources = SubscriptionSourcesViewModel();
      final downloads = DownloadsViewModel(
        service: FileDownloadService(
          targets: LocalDownloadTargetFactory(),
          localCopies: copies,
        ),
      );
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
                peers: const [],
                compact: width < 600,
                sources: sources,
                downloads: downloads,
              ),
            ),
          ),
        );
        expect(find.text('本地未检查'), findsOneWidget);
        Future<void> checked() {
          final done = Completer<void>();
          void changed() {
            final status = downloads.localCopyStatus(sub);
            if (status != LocalCopyStatus.checking &&
                status != LocalCopyStatus.unchecked) {
              downloads.removeListener(changed);
              done.complete();
            }
          }

          downloads.addListener(changed);
          return done.future;
        }

        final modified = checked();
        await tester.tap(find.byTooltip('检查本地文件'));
        // 真实文件读取交给事件循环，不依赖来源在线。
        await finish(tester, modified);
        await tester.pumpAndSettle();
        expect(find.text('本地已修改'), findsOneWidget);
        expect(await tester.runAsync(file.readAsString), 'abd');
        await tester.runAsync(file.delete);
        final missing = checked();
        await tester.tap(find.byTooltip('检查本地文件'));
        await finish(tester, missing);
        await tester.pumpAndSettle();
        expect(find.text('本地文件已删除'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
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
