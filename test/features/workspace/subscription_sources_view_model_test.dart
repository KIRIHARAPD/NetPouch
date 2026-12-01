import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/features/workspace/subscription_sources_view_model.dart';

import '../../core/subscriptions/subscriptions_repository_test.dart'
    show subscription, sourceId, secondId, shareId, version;
import 'terminal_selection_test.dart' show peer;

SharedCatalog sourceCatalog(
  String id, {
  bool empty = false,
  String revision = version,
}) => SharedCatalog(
  terminalId: id,
  files: empty
      ? []
      : [
          SharedFileMetadata(
            shareId: shareId,
            name: '文件.txt',
            sizeBytes: 42,
            version: revision,
          ),
        ],
);

void main() {
  test('恢复后重新核对共享状态，同来源只请求一次，改名不重复联网', () async {
    var requests = 0;
    final model = SubscriptionSourcesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) async {
        requests++;
        return sourceCatalog(expectedTerminalId);
      },
    );
    addTearDown(model.dispose);
    final saved = [subscription(), subscription(id: secondId)];
    model.update(
      peers: [peer(id: sourceId)],
      subscriptions: saved,
    );
    await model.refresh();
    expect(model.status(saved.first), SubscriptionSourceStatus.shared);
    expect(model.status(saved.last), SubscriptionSourceStatus.withdrawn);
    expect(requests, 1);
    model.update(
      peers: [peer(id: sourceId, name: '来源改名')],
      subscriptions: saved,
    );
    await Future<void>.delayed(Duration.zero);
    expect(requests, 1);
  });

  test('请求失败、停止共享和登记版本变化分开表示，不改写订阅', () async {
    var response = 0;
    final saved = subscription();
    final model = SubscriptionSourcesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) async {
        if (response == 0) throw const FormatException('模拟连接失败');
        return sourceCatalog(
          expectedTerminalId,
          empty: response == 1,
          revision: response == 2 ? secondId : version,
        );
      },
    );
    addTearDown(model.dispose);
    model.update(
      peers: [peer(id: sourceId)],
      subscriptions: [saved],
    );
    await model.refresh();
    expect(model.status(saved), SubscriptionSourceStatus.failed);
    response = 1;
    await model.refresh();
    expect(model.status(saved), SubscriptionSourceStatus.withdrawn);
    response = 2;
    await model.refresh();
    expect(model.status(saved), SubscriptionSourceStatus.changed);
    expect(saved.file.version, version);
    response = 3;
    await model.refresh();
    expect(model.status(saved), SubscriptionSourceStatus.shared);
  });

  test('换址及来源消失后旧响应失效，重新发现后重新核对', () async {
    final pending = <Completer<SharedCatalog>>[];
    final model = SubscriptionSourcesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) {
        final completer = Completer<SharedCatalog>();
        pending.add(completer);
        return completer.future;
      },
    );
    addTearDown(model.dispose);
    final saved = subscription();
    model.update(
      peers: [peer(id: sourceId)],
      subscriptions: [saved],
    );
    model.update(
      peers: [peer(id: sourceId, host: '192.168.1.22')],
      subscriptions: [saved],
    );
    expect(pending, hasLength(2));
    final checking = model.refresh();
    pending[1].complete(sourceCatalog(sourceId));
    await checking;
    pending[0].complete(sourceCatalog(sourceId, empty: true));
    await Future<void>.delayed(Duration.zero);
    expect(model.status(saved), SubscriptionSourceStatus.shared);
    model.update(peers: [], subscriptions: [saved]);
    expect(model.status(saved), SubscriptionSourceStatus.unavailable);
    model.update(
      peers: [peer(id: sourceId)],
      subscriptions: [saved],
    );
    expect(model.status(saved), SubscriptionSourceStatus.checking);
    model.update(peers: [], subscriptions: [saved]);
    pending[2].complete(sourceCatalog(sourceId));
    await Future<void>.delayed(Duration.zero);
    expect(model.status(saved), SubscriptionSourceStatus.unavailable);
  });

  test('最多并行两个来源，排队来源取消后不再联网，刷新合并进行中的请求', () async {
    final thirdId = '919108f7-52d1-4320-9bac-f847db4148ac';
    final pending = <String, Completer<SharedCatalog>>{};
    final model = SubscriptionSourcesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) {
        final completer = Completer<SharedCatalog>();
        pending[expectedTerminalId] = completer;
        return completer.future;
      },
    );
    addTearDown(model.dispose);
    final peers = [peer(id: sourceId), peer(id: secondId), peer(id: thirdId)];
    model.update(
      peers: peers,
      subscriptions: [
        subscription(),
        subscription(source: secondId),
        subscription(source: thirdId),
      ],
    );
    final refreshing = model.refresh();
    expect(pending.keys, [sourceId, secondId]);
    model.update(
      peers: peers,
      subscriptions: [
        subscription(),
        subscription(source: secondId),
      ],
    );
    pending[sourceId]!.complete(sourceCatalog(sourceId));
    pending[secondId]!.complete(sourceCatalog(secondId));
    await refreshing;
    expect(pending.keys, [sourceId, secondId]);
  });

  test('销毁时释放排队任务，已开始请求完成后不通知旧页面', () async {
    final pending = Completer<SharedCatalog>();
    final model = SubscriptionSourcesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) => pending.future,
    );
    var notices = 0;
    model.addListener(() {
      notices++;
    });
    model.update(
      peers: [peer(id: sourceId)],
      subscriptions: [subscription()],
    );
    final checking = model.refresh();
    final before = notices;
    model.dispose();
    pending.complete(sourceCatalog(sourceId));
    await checking;
    expect(notices, before);
  });

  test('前一个来源完成后启动排队来源，全部刷新等待最后一项完成', () async {
    const thirdId = '919108f7-52d1-4320-9bac-f847db4148ac';
    final pending = <String, Completer<SharedCatalog>>{};
    final model = SubscriptionSourcesViewModel(
      fetchCatalog: (_, {required expectedTerminalId}) {
        final completer = Completer<SharedCatalog>();
        pending[expectedTerminalId] = completer;
        return completer.future;
      },
    );
    addTearDown(model.dispose);
    model.update(
      peers: [
        peer(id: sourceId),
        peer(id: secondId),
        peer(id: thirdId),
      ],
      subscriptions: [
        subscription(),
        subscription(source: secondId),
        subscription(source: thirdId),
      ],
    );
    var complete = false;
    final refreshing = model.refresh().then((_) {
      complete = true;
    });
    expect(pending, hasLength(2));
    pending[sourceId]!.complete(sourceCatalog(sourceId));
    await Future<void>.delayed(Duration.zero);
    expect(pending, hasLength(3));
    pending[secondId]!.complete(sourceCatalog(secondId));
    await Future<void>.delayed(Duration.zero);
    expect(complete, false);
    pending[thirdId]!.complete(sourceCatalog(thirdId));
    await refreshing;
    expect(
      model.status(subscription(source: thirdId)),
      SubscriptionSourceStatus.shared,
    );
  });
}
