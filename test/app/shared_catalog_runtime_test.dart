import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/app_runtime.dart';
import 'package:netpouch/core/discovery/peer_resolver.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/protocol/shared_catalog_client.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';
import 'package:netpouch/features/workspace/remote_files_view_model.dart';

import '../core/protocol/shared_catalog_test.dart' show file;
import '../features/workspace/terminal_selection_test.dart'
    show localId, peerId;

void main() {
  test('真实回环链路完成发现候选核验和共享浏览，撤销后刷新清单为空', () async {
    final terminal = TerminalIdentityRepository(
      identity: const TerminalIdentity(terminalId: peerId, name: '提供方'),
    );
    final files = SharedFilesRepository();
    final runtime = AppRuntime(
      terminalRepository: terminal,
      platform: PeerPlatform.windows,
      sharedFilesRepository: files,
    );
    addTearDown(terminal.close);
    addTearDown(runtime.close);
    await files.addAll([file]);
    final address = await runtime.start();
    final resolved = await PeerResolver(localTerminalId: localId).resolve(
      PeerDiscovered(
        serviceKey: '测试服务记录',
        advertisedTerminalId: peerId,
        addresses: [address],
      ),
    );
    expect(resolved.status, PeerResolutionStatus.verified);
    final model = RemoteFilesViewModel();
    addTearDown(model.dispose);
    await model.show(resolved.peer);
    expect(model.catalog!.terminalId, peerId);
    expect(model.catalog!.files.single.shareId, files.files.single.shareId);
    await files.remove(file);
    await model.refresh();
    expect(model.catalog!.files, isEmpty);
    final stillAvailable = await SharedCatalogClient().fetch(
      address,
      expectedTerminalId: peerId,
    );
    expect(stillAvailable.files, isEmpty);
  });
}
