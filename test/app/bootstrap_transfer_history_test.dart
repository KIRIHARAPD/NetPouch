import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpouch/app/app_bootstrap.dart';
import 'package:netpouch/app/app_shell.dart';
import 'package:netpouch/app/app_theme.dart';
import 'package:netpouch/app/network_preparation.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/transfer_record.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';

import 'app_bootstrap_test.dart'
    show candidates, finish, sessionFuture, RealHttpOverrides;

/// 用正式启动入口验证历史的会话归属，不绕过网络重试与身份恢复。
void main() {
  Future<AppSession> mount(WidgetTester tester, Directory directory) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: AppBootstrap(
          networkPreparation: NetworkPreparation(
            queryCandidates: () => candidates([]),
          ),
          openSharedFilesStore: () async =>
              SharedFilesJsonStore(File('${directory.path}/shared_files.json')),
        ),
      ),
    );
    final session = await finish(tester, sessionFuture(tester));
    await tester.pumpAndSettle();
    return session;
  }

  Future<void> close(WidgetTester tester, AppSession session) async {
    // 界面先停止订阅，收发服务排空后才能关闭历史写入器和身份锁。
    await tester.pumpWidget(const SizedBox.shrink());
    await finish(tester, session.runtime.close());
    await finish(tester, session.downloads.close());
    await finish(tester, session.history.close());
    await finish(tester, session.subscriptions.close());
    await finish(tester, session.sharedFiles.close());
    await finish(tester, session.terminal.close());
  }

  Future<void> receive(
    WidgetTester tester,
    AppSession session,
    Directory directory,
  ) async {
    final source = (await tester.runAsync(
      () => File('${directory.path}/来源.txt').writeAsString('abc'),
    ))!;
    await finish(
      tester,
      session.sharedFiles.addAll([
        SharedFile(
          name: '来源.txt',
          path: source.path,
          referenceKey: source.path,
          sizeBytes: 3,
        ),
      ]),
    );
    await finish(tester, session.runtime.sharedSources!.refresh());
    final file = session.runtime.sharedSources!.catalogFiles.single;
    final address = session.runtime.address!;
    final result = await HttpOverrides.runWithHttpOverrides(
      () => finish(tester, () async {
        final client = HttpClient()..findProxy = (_) => 'DIRECT';
        try {
          final request = await client.getUrl(
            Uri(
              scheme: 'http',
              host: address.host,
              port: address.port,
              path: '/v1/shares/${file.shareId}/content',
            ),
          );
          request.headers.set(
            FileTransferProtocol.terminalHeader,
            session.terminal.identity.terminalId,
          );
          request.headers.set(FileTransferProtocol.versionHeader, file.version);
          request.headers.set(
            HttpHeaders.ifMatchHeader,
            FileTransferProtocol.etag(file.contentSha256!),
          );
          final response = await request.close();
          final bytes = await response.fold<List<int>>(
            [],
            (bytes, chunk) => bytes..addAll(chunk),
          );
          return (response.statusCode, bytes);
        } finally {
          client.close(force: true);
        }
      }()),
      RealHttpOverrides(),
    );
    expect(result.$1, 200);
    expect(result.$2, [97, 98, 99]);
  }

  testWidgets('正式会话网络重试复用历史，退出排空后重启恢复原身份下的发送记录', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-history-bootstrap-'),
    ))!;
    AppSession? session;
    try {
      session = await mount(tester, directory);
      await receive(tester, session, directory);
      final history = session.history;
      final identity = session.terminal.identity.terminalId;
      await finish(
        tester,
        tester.widget<AppShell>(find.byType(AppShell)).onRetryNetwork!(),
      );
      session = await finish(tester, sessionFuture(tester));
      expect(session.history, same(history));
      expect(history.records.single.result, TransferResult.sent);
      expect(history.records.single.requesterId, isNull);
      final recordId = history.records.single.id;
      await close(tester, session);
      session = null;
      session = await mount(tester, directory);
      expect(session.terminal.identity.terminalId, identity);
      expect(session.history.records.single.id, recordId);
      expect(session.history.records.single.observedBytes, 3);
      expect(session.history.hasUnsavedChanges, false);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('传输历史'));
      await tester.pumpAndSettle();
      expect(find.text('发送请求 · 数据已发送'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      if (session != null) await close(tester, session);
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });

  testWidgets('历史文件损坏不会阻止正式启动或文件发送，也不会覆盖原始损坏内容', (tester) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('netpouch-history-corrupt-'),
    ))!;
    final file = File('${directory.path}/transfer_history.json');
    AppSession? session;
    try {
      await tester.runAsync(() => file.writeAsString('保留待修复的历史内容'));
      session = await mount(tester, directory);
      expect(session.history.warning, isNotNull);
      await receive(tester, session, directory);
      expect(session.history.records, isEmpty);
      await close(tester, session);
      session = null;
      expect(await tester.runAsync(file.readAsString), '保留待修复的历史内容');
      expect(tester.takeException(), isNull);
    } finally {
      if (session != null) await close(tester, session);
      await tester.runAsync(() => directory.delete(recursive: true));
    }
  });
}
