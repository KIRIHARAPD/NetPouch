import 'package:flutter/foundation.dart';

import '../core/ports/desktop_host.dart';

/// 合并菜单、设置页和重复点击的退出请求；等待业务资源收束后才销毁原生窗口。
class DesktopLifecycle extends ChangeNotifier {
  DesktopLifecycle(this.host, {required this.shutdown});
  final DesktopHost host;
  final Future<void> Function() shutdown;
  Future<void>? _initializing;
  Future<void>? _exit;
  bool _disposed = false;
  bool ready = false;
  bool exiting = false;
  String? error;
  Future<void> initialize() => _initializing ??= () async {
    try {
      ready = await host.initialize(requestExit, (value) {
        ready = value;
        if (!_disposed) notifyListeners();
      });
    } catch (_) {
      ready = false;
    }
    if (!_disposed) notifyListeners();
  }();
  Future<void> requestExit() {
    if (_disposed) return Future.value();
    // 先保存合并后的 Future，再执行可能同步失败的外壳或清理调用。
    return _exit ??= Future<void>.microtask(_runExit);
  }

  Future<void> _runExit() async {
    exiting = true;
    error = null;
    if (!_disposed) notifyListeners();
    try {
      await shutdown();
      await host.completeExit();
    } catch (_) {
      error = '无法退出程序，请重试';
      try {
        await host.cancelExit();
      } catch (_) {}
    } finally {
      exiting = false;
      if (error != null) _exit = null;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    host.dispose();
    super.dispose();
  }
}
