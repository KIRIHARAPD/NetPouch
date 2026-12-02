import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/app_runtime.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/protocol/shared_catalog_client.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';

import '../support/source_file_watcher_fake.dart';

const terminalId = '919108f7-52d1-4320-9bac-f847db4148a8';

void main() {
  test('真实 HTTP 公布检查后的内容版本，删除和恢复保留身份并更新可用性', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-checked-http-',
    );
    final file = await File('${directory.path}/原文件.txt').writeAsString('abc');
    final repository = SharedFilesRepository();
    await repository.addAll([
      SharedFile(
        name: '原文件.txt',
        path: file.path,
        referenceKey: file.path,
        sizeBytes: 3,
      ),
    ]);
    final identity = TerminalIdentityRepository(
      identity: const TerminalIdentity(terminalId: terminalId, name: '本机'),
    );
    final runtime = AppRuntime(
      terminalRepository: identity,
      platform: PeerPlatform.windows,
      sharedFilesRepository: repository,
      sourceWatcher: ManualSourceFileWatcher(),
    );
    try {
      final address = await runtime.start();
      await runtime.sharedSources!.refresh();
      final client = SharedCatalogClient();
      final before = (await client.fetch(
        address,
        expectedTerminalId: terminalId,
      )).files.single;
      expect(before.available, true);
      expect(before.contentSha256, isNotNull);
      await file.delete();
      await runtime.sharedSources!.refresh();
      final missing = (await client.fetch(
        address,
        expectedTerminalId: terminalId,
      )).files.single;
      expect(missing.shareId, before.shareId);
      expect(missing.available, false);
      expect(missing.contentSha256, isNull);
      await file.writeAsString('abd');
      await runtime.sharedSources!.refresh();
      final after = (await client.fetch(
        address,
        expectedTerminalId: terminalId,
      )).files.single;
      expect(after.available, true);
      expect(after.shareId, before.shareId);
      expect(after.version, isNot(before.version));
      expect(after.contentSha256, isNot(before.contentSha256));
    } finally {
      await runtime.close();
      await repository.close();
      await identity.close();
      await directory.delete(recursive: true);
    }
  });
}
