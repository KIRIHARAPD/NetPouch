import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/file_replacement.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/features/workspace/subscriptions_view_model.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';
import 'package:netpouch/features/workspace/widgets/subscribed_files_list.dart';
import 'package:netpouch/platform/windows_file_replacement.dart';

import '../../app/app_bootstrap_test.dart' show finish, RealHttpOverrides;
import '../../platform/windows_file_replacement_test.dart'
    show ReplacementNativeStub;
import 'subscription_update_save_test.dart' show UpdateHarness, updatedVersion;
import 'subscription_overwrite_test.dart' show overwrite;

class ObservedReplacement extends WindowsFileReplacement {
  ObservedReplacement(ReplacementNative native) : super(native: native);
  Completer<void>? inspected;
  @override
  Future<ReplacementApproval> inspect(
    String target,
    TransferCancellation token,
  ) async {
    final result = await super.inspect(target, token);
    if (!(inspected?.isCompleted ?? true)) inspected!.complete();
    return result;
  }
}

void main() {
  for (final width in [320.0, 1000.0]) {
    testWidgets('宽度 $width 放大文字时明确确认本地修改，取消不下载，离线继续覆盖保留备份', (tester) async {
      tester.view.physicalSize = Size(width, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final native = ReplacementNativeStub();
      final replacement = ObservedReplacement(native);
      final h = (await tester.runAsync(
        () => HttpOverrides.runWithHttpOverrides(
          () => UpdateHarness.start(replacements: replacement),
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
      final peers = [h.source];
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
        await mount();
        await tester.tap(find.text('查看更新'));
        await tester.pumpAndSettle();
        replacement.inspected = Completer<void>();
        await tester.tap(find.text('覆盖原位置'));
        await finish(tester, replacement.inspected!.future);
        await tester.pumpAndSettle();
        expect(find.text('覆盖本地修改？'), findsOneWidget);
        expect(find.textContaining('此文件已在本地修改'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(h.server.contentRequests, 0);
        expect(native.replacements, 0);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        native.code = 32;
        await tester.runAsync(
          () => HttpOverrides.runWithHttpOverrides(
            () => overwrite(h),
            RealHttpOverrides(),
          ),
        );
        native.code = 0;
        final backup = h.model.updateTask(old)!.replacement!.backup;
        sources.update(peers: [], subscriptions: [old]);
        await tester.runAsync(h.server.close);
        await mount(offline: true);
        await tester.pumpAndSettle();
        await tester.tap(find.text('查看更新'));
        await tester.pumpAndSettle();
        replacement.inspected = Completer<void>();
        await tester.tap(find.text('继续覆盖'));
        await finish(tester, replacement.inspected!.future);
        await tester.pumpAndSettle();
        expect(find.text('确认覆盖'), findsOneWidget);
        expect(find.text('覆盖本地修改？'), findsOneWidget);
        final accepted = Completer<void>();
        void changed() {
          if (h.subscription.file.version == updatedVersion &&
              !h.model.hasPendingUpdate(old) &&
              !accepted.isCompleted) {
            accepted.complete();
          }
        }

        h.model.addListener(changed);
        await tester.tap(find.text('确认覆盖'));
        await finish(tester, accepted.future);
        h.model.removeListener(changed);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.textContaining('旧文件备份：'), findsOneWidget);
        expect(await tester.runAsync(h.oldFile.readAsString), 'abc');
        expect(
          await tester.runAsync(() => File(backup).readAsString()),
          '用户修改过的本地内容',
        );
        expect(h.server.contentRequests, 1);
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
