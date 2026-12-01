import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';

void main() {
  const labels = {
    AppNetworkStatus.localMode: '本机模式',
    AppNetworkStatus.interfaceRequired: '待选择网卡',
    AppNetworkStatus.selectedInterfaceUnavailable: '所选网卡不可用',
    AppNetworkStatus.addressRequired: '待选择地址',
    AppNetworkStatus.selectedAddressUnavailable: '所选地址不可用',
    AppNetworkStatus.preparationFailed: '网络准备失败',
    AppNetworkStatus.listening: '服务已启动',
    AppNetworkStatus.published: '服务已发布',
    AppNetworkStatus.publishFailed: '服务发布失败',
    AppNetworkStatus.discoveryFailed: '设备发现失败',
    AppNetworkStatus.listenFailed: '监听失败',
    AppNetworkStatus.retrying: '正在重试网络',
    AppNetworkStatus.retryFailed: '网络重试失败',
    AppNetworkStatus.stopped: '服务未启动',
  };
  for (final width in [800.0, 320.0]) {
    testWidgets('宽度 $width 时状态可更新，放大文字及切换页面后仍正常显示', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final terminal = TerminalIdentityRepository(
        identity: const TerminalIdentity(
          terminalId: '919108f7-52d1-4320-9bac-f847db4148a8',
          name: '测试终端',
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        final closing = terminal.close();
        await tester.pump();
        await closing;
      });
      final files = SharedFilesRepository();
      var retries = 0;
      for (final scale in [1.0, 1.3]) {
        for (final entry in labels.entries) {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: AppShell(
                sharedFilesRepository: files,
                terminalRepository: terminal,
                networkStatus: entry.key,
                networkOptions: const [
                  AppNetworkOption(
                    adapterName: 'a',
                    name: '家中有线网络',
                    addresses: '192.168.1.12',
                  ),
                  AppNetworkOption(
                    adapterName: 'b',
                    name: '名称很长的无线网络适配器',
                    addresses: 'fe80::1234:abcd:ef12:3456%25、192.168.2.12',
                  ),
                ],
                selectedNetworkAdapterName: 'a',
                onSelectNetwork: (_) async {},
                addressOptions: const [
                  AppNetworkAddressOption(
                    address: '192.168.1.12',
                    label: '192.168.1.12',
                  ),
                  AppNetworkAddressOption(
                    address: 'fe80::1234:abcd:ef12:3456',
                    label: 'fe80::1234:abcd:ef12:3456%25',
                  ),
                ],
                addressAdapterName: 'a',
                selectedAddress: '192.168.1.12',
                onSelectAddress: (_, _) async {},
                onRetryNetwork: () async {
                  retries++;
                },
              ),
            ),
          );
          await tester.pumpAndSettle();
          final status = find.byKey(const ValueKey('app-network-status'));
          expect(status, findsOneWidget);
          expect(tester.widget<Text>(status).data, entry.value);
          expect(
            tester
                .widget<PopupMenuButton<AppNetworkChoice>>(
                  find.byKey(const ValueKey('select-network')),
                )
                .enabled,
            entry.key != AppNetworkStatus.retrying,
          );
          final button = find.byKey(const ValueKey('retry-network'));
          expect(
            tester.widget<IconButton>(button).onPressed,
            entry.key == AppNetworkStatus.retrying ? isNull : isNotNull,
          );
          final before = retries;
          await tester.tap(button);
          await tester.pump();
          expect(
            retries,
            before + (entry.key == AppNetworkStatus.retrying ? 0 : 1),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '${entry.value}，宽度 $width，文字比例 $scale',
          );
          final statusY = tester.getCenter(status).dy;
          expect(statusY, width > 620 ? greaterThan(800) : lessThan(54));
        }
      }
      await tester.tap(find.byKey(const ValueKey('select-network')));
      await tester.pumpAndSettle();
      expect(find.text('家中有线网络'), findsOneWidget);
      expect(find.text('名称很长的无线网络适配器'), findsOneWidget);
      expect(find.text('监听地址'), findsOneWidget);
      expect(find.text('fe80::1234:abcd:ef12:3456%25'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsNWidgets(2));
      expect(tester.takeException(), isNull);
      Navigator.of(tester.element(find.text('家中有线网络'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.text('服务未启动'), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
