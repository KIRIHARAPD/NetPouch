import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';
import 'package:netpouch/features/workspace/subscriptions_view_model.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/features/workspace/widgets/subscribed_files_list.dart';

import '../../app/app_bootstrap_test.dart' show finish, RealHttpOverrides;
import '../../core/transfer/file_download_test.dart' show provider;
import 'subscription_update_save_test.dart' show UpdateHarness, updatedVersion;

void main() {
  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 放大文字时可取消新版选择，离线重试登记后关闭弹窗', (tester) async {
      tester.view.physicalSize = Size(width, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final h = (await tester.runAsync(
        () => HttpOverrides.runWithHttpOverrides(
          UpdateHarness.start,
          RealHttpOverrides(),
        ),
      ))!;
      final old = h.subscription;
      final subscriptions = SubscriptionsViewModel(repository: h.subscriptions);
      final sources = SubscriptionSourcesViewModel(
        fetchCatalog: (_, {required expectedTerminalId}) async => SharedCatalog(
          terminalId: expectedTerminalId,
          files: [h.server.metadata],
        ),
      );
      final peers = [provider(h.server.address)];
      sources.update(peers: peers, subscriptions: [old]);
      await sources.refresh();
      Future<void> mount({bool offline = false}) => tester.pumpWidget(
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
              peers: offline ? [] : peers,
              compact: width < 600,
              sources: sources,
              downloads: h.model,
            ),
          ),
        ),
      );
      try {
        h.picker.selected = null;
        await mount();
        await tester.tap(find.text('查看更新'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('另存新版'));
        await tester.pumpAndSettle();
        expect(h.picker.calls, 1);
        expect(h.server.contentRequests, 0);
        expect(h.updates.find(old.key), isNull);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        h.picker.selected = h.destination;
        h.subscriptionStore.fail = true;
        await tester.runAsync(
          () => HttpOverrides.runWithHttpOverrides(h.save, RealHttpOverrides()),
        );
        h.subscriptionStore.fail = false;
        sources.update(peers: [], subscriptions: [old]);
        await tester.runAsync(h.server.close);
        await mount(offline: true);
        await tester.pumpAndSettle();
        expect(find.text('查看更新'), findsOneWidget);
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '取消订阅'))
              .onPressed,
          isNull,
        );
        await tester.tap(find.text('查看更新'));
        await tester.pumpAndSettle();
        expect(find.text('重试登记'), findsOneWidget);
        expect(find.textContaining('订阅登记失败'), findsOneWidget);
        expect(tester.takeException(), isNull);
        final accepted = Completer<void>();
        void completed() {
          if (h.subscription.file.version == updatedVersion &&
              !h.model.hasPendingUpdate(old) &&
              !accepted.isCompleted) {
            accepted.complete();
          }
        }

        h.model.addListener(completed);
        await tester.tap(find.text('重试登记'));
        await finish(tester, accepted.future);
        await tester.pumpAndSettle();
        h.model.removeListener(completed);
        expect(find.byType(AlertDialog), findsNothing);
        expect(h.subscription.file.version, updatedVersion);
        expect(h.server.contentRequests, 1);
        expect(await tester.runAsync(h.oldFile.readAsString), '用户修改过的本地内容');
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        sources.dispose();
        subscriptions.dispose();
        await finish(tester, h.model.close());
        await finish(tester, h.subscriptions.close());
        await tester.runAsync(h.close);
      }
    });
  }
}
