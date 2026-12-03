import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/platform/windows_desktop_host.dart';
import 'package:netpouch/core/ports/desktop_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('netpouch/desktop-test');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<void> native(String method, [Object? arguments]) async {
    final reply = Completer<void>();
    messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      (_) => reply.complete(),
    );
    await reply.future;
  }

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test('单实例通道区分主实例与已转交，显示和标记退出使用独立方法', () async {
    final calls = <MethodCall>[];
    var primary = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'claimInstance' ? primary : null;
    });
    final host = WindowsDesktopHost(channel: channel);
    expect(await host.claimInstance('C:/应用数据'), true);
    primary = false;
    expect(await host.claimInstance('C:/应用数据'), false);
    await host.showWindow();
    await host.beginExit();
    expect(calls.first.arguments, 'C:/应用数据');
    expect(calls.map((c) => c.method), [
      'claimInstance',
      'claimInstance',
      'showWindow',
      'beginExit',
    ]);
    host.dispose();
  });
  test('忙碌和无效响应转为中文错误，旧 runner 保留文件锁回退', () async {
    final host = WindowsDesktopHost(channel: channel);
    expect(await host.claimInstance('C:/应用数据'), true);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'instance_busy'),
    );
    await expectLater(
      host.claimInstance('C:/应用数据'),
      throwsA(
        isA<DesktopInstanceException>().having(
          (e) => e.message,
          '中文错误',
          contains('稍后重试'),
        ),
      ),
    );
    messenger.setMockMethodCallHandler(channel, (_) async => '无效状态');
    await expectLater(
      host.claimInstance('C:/应用数据'),
      throwsA(isA<DesktopInstanceException>()),
    );
    host.dispose();
  });
  test('通道注册退出回调，收到托盘重建结果时更新状态，完成和取消使用不同命令', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return call.method == 'initialize' ? true : null;
    });
    final host = WindowsDesktopHost(channel: channel);
    var exits = 0;
    final states = <bool>[];
    expect(
      await host.initialize(() async {
        exits++;
      }, states.add),
      true,
    );
    await native('requestExit');
    await native('availabilityChanged', false);
    await native('availabilityChanged', true);
    await host.cancelExit();
    await host.completeExit();
    expect(exits, 1);
    expect(states, [false, true]);
    expect(calls, ['initialize', 'cancelExit', 'completeExit']);
    host.dispose();
    await native('requestExit');
    expect(exits, 1);
  });
  test('通道不存在或系统拒绝托盘时返回不可用，不把错误当成后台已就绪', () async {
    final host = WindowsDesktopHost(channel: channel);
    expect(await host.initialize(() async {}, (_) {}), false);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'tray_failed'),
    );
    expect(await host.initialize(() async {}, (_) {}), false);
    host.dispose();
  });
}
