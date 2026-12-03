import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/ports/notification_host.dart';
import 'package:netpouch/platform/windows_notification_host.dart';

import '../core/transfer/transfer_history_repository_test.dart'
    show historyTaskId;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('netpouch/notifications-test');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Future<void> event(Object? arguments) async {
    final done = Completer<void>();
    messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall('finished', arguments)),
      (_) => done.complete(),
    );
    await done.future;
  }

  test('通知通道传递本机记录 ID 和文本，只接纳有效的点击或关闭回调', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'initialize'
          ? true
          : call.method == 'show'
          ? 'shown'
          : null;
    });
    final host = WindowsNotificationHost(channel: channel);
    final events = <NoticeEvent>[];
    final subscription = host.events.listen(events.add);
    expect(await host.initialize(), true);
    expect(
      await host.show(historyTaskId, '文件已保存', '文件.txt'),
      NoticeDelivery.shown,
    );
    expect((calls.last.arguments as Map)['id'], historyTaskId);
    await event({'id': '无效', 'clicked': true});
    await event({'id': historyTaskId, 'clicked': true});
    expect(events, hasLength(1));
    expect(events.single.clicked, true);
    await host.clear();
    expect(calls.last.method, 'clear');
    await subscription.cancel();
    host.dispose();
  });
  test('没有原生实现、系统异常和未知返回值均不冒充通知成功', () async {
    final host = WindowsNotificationHost(channel: channel);
    expect(await host.initialize(), false);
    expect(await host.show(historyTaskId, '完成', '文件'), NoticeDelivery.failed);
    messenger.setMockMethodCallHandler(channel, (_) async => '未知状态');
    expect(await host.show(historyTaskId, '完成', '文件'), NoticeDelivery.failed);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'notice_failed'),
    );
    expect(await host.show(historyTaskId, '完成', '文件'), NoticeDelivery.failed);
    await host.clear();
    host.dispose();
  });
}
