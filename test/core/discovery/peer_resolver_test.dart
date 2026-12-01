import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/discovery/peer_resolver.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/models/peer_discovery_event.dart';
import 'package:netpouch/core/protocol/terminal_metadata_client.dart';

import '../protocol/terminal_metadata_client_test.dart'
    show sampleId, otherId, validJson, stub, writeJson;

PeerDiscovered observation(
  List<PeerAddress> addresses, {
  String id = sampleId,
}) => PeerDiscovered(
  serviceKey: '测试服务记录',
  advertisedTerminalId: id,
  addresses: addresses,
);

void main() {
  test('本机记录在请求前过滤，不读取时钟或猜测远端状态', () async {
    var requests = 0;
    final address = await stub((request) {
      requests++;
      return writeJson(request, validJson());
    });
    final event = observation([address], id: otherId);
    final result = await PeerResolver(
      localTerminalId: otherId,
      clock: () => throw StateError('本机记录不应更新时间'),
    ).resolve(event);
    expect(result.status, PeerResolutionStatus.ignoredSelf);
    expect(result.observation, same(event));
    expect(requests, 0);
    expect(result.peer, isNull);
    expect(result.failures, isEmpty);
    expect(result.unattemptedAddresses, [address]);
  });

  test('多个成功地址全部保留，资料和本机观察时间取最后一次成功响应', () async {
    final first = await stub((request) => writeJson(request, validJson()));
    final second = await stub(
      (request) => writeJson(
        request,
        validJson()
          ..['name'] = '已改名的终端'
          ..['platform'] = 'android',
      ),
    );
    var ticks = 0;
    final result = await PeerResolver(
      localTerminalId: otherId,
      clock: () => DateTime(2026, 11, 30, 10, ++ticks),
    ).resolve(observation([first, second]));
    expect(result.status, PeerResolutionStatus.verified);
    expect(result.peer!.addresses, [first, second]);
    expect(result.peer!.terminalId, sampleId);
    expect(result.peer!.name, '已改名的终端');
    expect(result.peer!.platform, PeerPlatform.android);
    expect(result.peer!.protocolVersion, 1);
    expect(result.peer!.isOnline, true);
    expect(result.peer!.lastSeenAt, DateTime(2026, 11, 30, 10, 2).toUtc());
    expect(result.peer!.lastSeenAt.isUtc, true);
    expect(result.failures, isEmpty);
    expect(result.unattemptedAddresses, isEmpty);
  });

  test('第一个地址身份不符时继续核验其他地址，错误地址不进入终端快照', () async {
    final wrong = await stub(
      (request) => writeJson(request, validJson()..['terminalId'] = otherId),
    );
    final good = await stub((request) => writeJson(request, validJson()));
    final result = await PeerResolver(localTerminalId: otherId)
        .resolve(observation([wrong, good]));
    expect(result.status, PeerResolutionStatus.verified);
    expect(result.peer!.addresses, [good]);
    expect(result.failures.keys, [wrong]);
    expect(
      result.failures[wrong],
      isA<TerminalMetadataException>().having(
        (error) => error.reason,
        '错误分类',
        TerminalMetadataError.identityMismatch,
      ),
    );
  });

  test('所有候选未通过时仅返回未核验结果，保留协议及 HTTP 失败分类', () async {
    final unsupported = await stub(
      (request) => writeJson(request, validJson()..['protocolVersion'] = 2),
    );
    final failedHttp = await stub((request) async {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
    });
    final result = await PeerResolver(
      localTerminalId: otherId,
      clock: () => throw StateError('失败请求不应更新时间'),
    ).resolve(observation([unsupported, failedHttp]));
    expect(result.status, PeerResolutionStatus.unverified);
    expect(result.peer, isNull);
    expect(
      result.failures[unsupported],
      isA<TerminalMetadataException>().having(
        (error) => error.reason,
        '错误分类',
        TerminalMetadataError.unsupportedVersion,
      ),
    );
    expect(
      result.failures[failedHttp],
      isA<TerminalMetadataException>().having(
        (error) => error.statusCode,
        'HTTP 状态码',
        503,
      ),
    );
  });

  test('连接拒绝保留 SocketException，不中断后续候选核验', () async {
    final good = await stub((request) => writeJson(request, validJson()));
    final occupied = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final refused = PeerAddress(host: '127.0.0.1', port: occupied.port);
    await occupied.close();
    final result = await PeerResolver(localTerminalId: otherId)
        .resolve(observation([refused, good]));
    expect(result.peer!.addresses, [good]);
    expect(result.failures[refused], isA<SocketException>());
  });

  test('单地址超时后继续其他地址，保留超时且不更新失败地址的观察时间', () async {
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final slow = await stub((_) => release.future);
    final good = await stub((request) => writeJson(request, validJson()));
    var ticks = 0;
    final result = await PeerResolver(
      localTerminalId: otherId,
      client: TerminalMetadataClient(
        timeout: const Duration(milliseconds: 200),
      ),
      clock: () {
        ticks++;
        return DateTime.utc(2026, 11, 30);
      },
    ).resolve(observation([slow, good]));
    expect(result.status, PeerResolutionStatus.verified);
    expect(result.peer!.addresses, [good]);
    expect(result.failures[slow], isA<TimeoutException>());
    expect(ticks, 1);
  });

  test('单次达到地址上限后明确保留未尝试候选，不把它们当作失败', () async {
    var goodRequests = 0;
    final wrong = await stub(
      (request) => writeJson(request, validJson()..['terminalId'] = otherId),
    );
    final good = await stub((request) {
      goodRequests++;
      return writeJson(request, validJson());
    });
    final result = await PeerResolver(
      localTerminalId: otherId,
      maxAddresses: 1,
    ).resolve(observation([wrong, good]));
    expect(result.status, PeerResolutionStatus.unverified);
    expect(result.peer, isNull);
    expect(result.failures.keys, [wrong]);
    expect(result.unattemptedAddresses, [good]);
    expect(goodRequests, 0);
    expect(() => result.failures.clear(), throwsUnsupportedError);
    expect(() => result.unattemptedAddresses.clear(), throwsUnsupportedError);
  });

  test('发现新地址后重新核验，拒绝已被别的终端复用的旧地址，旧结果不变', () async {
    var currentId = sampleId;
    final oldAddress = await stub(
      (request) => writeJson(request, validJson()..['terminalId'] = currentId),
    );
    final newAddress = await stub(
      (request) => writeJson(request, validJson()..['name'] = '新地址上的终端'),
    );
    final resolver = PeerResolver(localTerminalId: otherId);
    final first = await resolver.resolve(observation([oldAddress]));
    currentId = otherId;
    final second = await resolver.resolve(
      observation([oldAddress, newAddress]),
    );
    expect(second.peer!.terminalId, first.peer!.terminalId);
    expect(second.peer!.addresses, [newAddress]);
    expect(second.peer!.name, '新地址上的终端');
    expect(first.peer!.addresses, [oldAddress]);
    expect(first.peer!.name, '书房电脑');
    expect(second.failures[oldAddress], isA<TerminalMetadataException>());
  });

  test('地址去重在发现模型中完成，相同候选不会重复请求', () async {
    var requests = 0;
    final address = await stub((request) {
      requests++;
      return writeJson(request, validJson());
    });
    final result = await PeerResolver(localTerminalId: otherId)
        .resolve(observation([address, address]));
    expect(requests, 1);
    expect(result.peer!.addresses, [address]);
    expect(() => result.peer!.addresses.clear(), throwsUnsupportedError);
  });

  test('核验器拒绝无效的本机 ID 和非正地址上限', () {
    expect(() => PeerResolver(localTerminalId: '无效 ID'), throwsArgumentError);
    for (final limit in [0, -1]) {
      expect(
        () => PeerResolver(localTerminalId: otherId, maxAddresses: limit),
        throwsArgumentError,
      );
    }
  });
}
