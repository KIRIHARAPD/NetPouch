import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/features/workspace/remote_files_view_model.dart';

import 'terminal_selection_test.dart' show peer, peerId, otherId;

SharedCatalog catalog(String id, {String name = '远端文件.txt'}) => SharedCatalog(
  terminalId: id,
  files: [
    SharedFileMetadata(
      shareId: peerId,
      name: name,
      sizeBytes: 42,
      version: otherId,
    ),
  ],
);

void main() {
  test('快速切换及返回本机后，迟到清单不能恢复或覆盖新终端', () async {
    final pending = <Completer<SharedCatalog>>[];
    final model = RemoteFilesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) {
        final completer = Completer<SharedCatalog>();
        pending.add(completer);
        return completer.future;
      },
    );
    addTearDown(model.dispose);
    final first = model.show(peer());
    final second = model.show(peer(id: otherId));
    pending[1].complete(catalog(otherId));
    await second;
    pending[0].complete(catalog(peerId));
    await first;
    expect(model.catalog!.terminalId, otherId);
    final refreshing = model.refresh();
    await model.show(null);
    pending[2].complete(catalog(otherId));
    await refreshing;
    expect(model.catalog, isNull);
    expect(model.loading, false);
  });

  test('改名不重复请求，换址重读且拒绝旧地址迟到结果', () async {
    final pending = <Completer<SharedCatalog>>[];
    final hosts = <String>[];
    final model = RemoteFilesViewModel(
      fetchCatalog: (address, {required expectedTerminalId}) {
        hosts.add(address.host);
        final completer = Completer<SharedCatalog>();
        pending.add(completer);
        return completer.future;
      },
    );
    addTearDown(model.dispose);
    final first = model.show(peer());
    model.show(peer(name: '改名'));
    expect(pending, hasLength(1));
    final second = model.show(peer(host: '192.168.1.22'));
    pending[1].complete(catalog(peerId, name: '新地址文件.txt'));
    await second;
    pending[0].complete(catalog(peerId, name: '旧地址文件.txt'));
    await first;
    expect(hosts, ['192.168.1.12', '192.168.1.22']);
    expect(model.catalog!.files.single.name, '新地址文件.txt');
  });

  test('候选失败尝试其他地址，失败不伪装为空清单且刷新可恢复', () async {
    var failed = true;
    final attempts = <String>[];
    final model = RemoteFilesViewModel(
      fetchCatalog: (address, {required expectedTerminalId}) async {
        attempts.add(address.host);
        if (failed || address.host == '192.168.1.12') {
          throw const FormatException('模拟失败');
        }
        return SharedCatalog(terminalId: expectedTerminalId, files: []);
      },
    );
    addTearDown(model.dispose);
    final target = peer().copyWith(
      addresses: [
        PeerAddress(host: '192.168.1.12', port: 8080),
        PeerAddress(host: '192.168.1.22', port: 8080),
      ],
    );
    await model.show(target);
    expect(model.catalog, isNull);
    expect(model.error, '无法读取对方共享清单，请重试');
    failed = false;
    await model.refresh();
    expect(model.catalog!.files, isEmpty);
    expect(model.error, isNull);
    expect(attempts, [
      '192.168.1.12',
      '192.168.1.22',
      '192.168.1.12',
      '192.168.1.22',
    ]);
  });

  test('重复刷新合并，销毁后的完成不通知界面', () async {
    final pending = Completer<SharedCatalog>();
    var calls = 0;
    var notices = 0;
    final model = RemoteFilesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) {
        calls++;
        return pending.future;
      },
    );
    model.addListener(() {
      notices++;
    });
    final loading = model.show(peer());
    final refresh = model.refresh();
    expect(calls, 1);
    final before = notices;
    model.dispose();
    pending.complete(catalog(peerId));
    await Future.wait([loading, refresh]);
    expect(notices, before);
    expect(model.catalog, isNull);
  });
}
