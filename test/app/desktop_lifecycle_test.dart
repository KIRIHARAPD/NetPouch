import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/desktop_lifecycle.dart';
import 'package:netpouch/core/ports/desktop_host.dart';

/// 不销毁测试进程，记录外壳调用顺序，模拟菜单与设置页同时发起退出。
class DesktopHostStub implements DesktopHost {
  bool primary = true;
  int claimed = 0, shown = 0, closing = 0;
  @override
  Future<bool> claimInstance(String directory) async {
    claimed++;
    return primary;
  }

  @override
  Future<void> showWindow() async {
    shown++;
  }

  @override
  Future<void> beginExit() async {
    closing++;
  }

  Future<void> Function()? exit;
  bool available = true, failExit = false, disposed = false;
  int initialized = 0, completed = 0, cancelled = 0;
  @override
  Future<bool> initialize(
    Future<void> Function() requestExit,
    void Function(bool) availabilityChanged,
  ) async {
    initialized++;
    exit = requestExit;
    return available;
  }

  @override
  Future<void> completeExit() async {
    if (failExit) throw StateError('模拟原生退出失败');
    completed++;
  }

  @override
  Future<void> cancelExit() async {
    cancelled++;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

void main() {
  test('托盘初始化只执行一次，重复退出等待同一次清理，成功后不会重复销毁窗口', () async {
    final host = DesktopHostStub();
    final gate = Completer<void>();
    var shutdowns = 0;
    final lifecycle = DesktopLifecycle(
      host,
      shutdown: () {
        shutdowns++;
        return gate.future;
      },
    );
    await lifecycle.initialize();
    await lifecycle.initialize();
    expect(host.initialized, 1);
    expect(lifecycle.ready, true);
    final first = host.exit!();
    final second = lifecycle.requestExit();
    expect(identical(first, second), true);
    await Future<void>.delayed(Duration.zero);
    expect(shutdowns, 1);
    expect(host.completed, 0);
    expect(lifecycle.exiting, true);
    gate.complete();
    await first;
    await lifecycle.requestExit();
    expect(host.completed, 1);
    expect(shutdowns, 1);
    lifecycle.dispose();
    expect(host.disposed, true);
  });
  test('清理失败保留窗口并允许明确重试，不提前发送原生退出', () async {
    final host = DesktopHostStub();
    var attempts = 0;
    final lifecycle = DesktopLifecycle(
      host,
      shutdown: () async {
        if (++attempts == 1) throw StateError('模拟清理失败');
      },
    );
    await lifecycle.initialize();
    await lifecycle.requestExit();
    expect(host.completed, 0);
    expect(host.cancelled, 1);
    expect(lifecycle.error, '无法退出程序，请重试');
    await lifecycle.requestExit();
    expect(host.completed, 1);
    expect(lifecycle.error, isNull);
    lifecycle.dispose();
  });
  test('原生退出失败后可重试，页面销毁不打断已接受的清理，也不响应新退出', () async {
    final host = DesktopHostStub()..failExit = true;
    final gate = Completer<void>();
    final lifecycle = DesktopLifecycle(host, shutdown: () => gate.future);
    await lifecycle.initialize();
    final closing = lifecycle.requestExit();
    gate.complete();
    await closing;
    expect(host.cancelled, 1);
    host.failExit = false;
    final retry = lifecycle.requestExit();
    lifecycle.dispose();
    await retry;
    expect(host.completed, 1);
    await lifecycle.requestExit();
    expect(host.completed, 1);
  });
  test('托盘不可用不冒充后台可用，仍可显式退出', () async {
    final host = DesktopHostStub()..available = false;
    final lifecycle = DesktopLifecycle(host, shutdown: () async {});
    await lifecycle.initialize();
    expect(lifecycle.ready, false);
    await lifecycle.requestExit();
    expect(host.completed, 1);
    lifecycle.dispose();
  });
}
