import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/subscriptions/subscriptions_repository.dart';
import 'package:netpouch/features/workspace/remote_files_view_model.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';
import 'package:netpouch/features/workspace/subscriptions_view_model.dart';
import 'package:netpouch/features/workspace/widgets/remote_shared_files_panel.dart';

import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription, sourceId, shareId, secondId;
import 'terminal_selection_test.dart' show peer;

SharedCatalog unavailable() => SharedCatalog(
  terminalId: sourceId,
  files: [
    SharedFileMetadata(
      shareId: shareId,
      name: '文件.txt',
      sizeBytes: 3,
      version: secondId,
      available: false,
    ),
  ],
);

void main() {
  test('失效记录仍在清单时显示暂不可用，不误报停止共享或覆盖订阅版本', () async {
    final saved = subscription();
    final model = SubscriptionSourcesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) async => unavailable(),
    );
    model.update(
      peers: [peer(id: sourceId)],
      subscriptions: [saved],
    );
    await model.refresh();
    expect(model.status(saved), SubscriptionSourceStatus.unavailable);
    model.dispose();
  });

  testWidgets('远端失效文件显示中文状态且禁用新订阅按钮', (tester) async {
    final repository = SubscriptionsRepository();
    final subscriptions = SubscriptionsViewModel(repository: repository);
    final remote = RemoteFilesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) async => unavailable(),
    );
    await remote.show(peer(id: sourceId));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: RemoteSharedFilesPanel(
            peer: peer(id: sourceId),
            model: remote,
            subscriptions: subscriptions,
          ),
        ),
      ),
    );
    expect(find.text('源文件不可用'), findsOneWidget);
    final button = tester.widget<TextButton>(
      find.byKey(const ValueKey('subscribe-$sourceId-$shareId')),
    );
    expect(button.onPressed, isNull);
    expect(repository.subscriptions, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    remote.dispose();
    subscriptions.dispose();
    await repository.close();
  });
}
