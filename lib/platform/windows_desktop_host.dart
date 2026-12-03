import 'package:flutter/services.dart';

import '../core/ports/desktop_host.dart';

/// 复用 runner 内的 Windows 托盘，通过单一通道请求有序退出，不新增原生插件。
class WindowsDesktopHost implements DesktopHost {
  WindowsDesktopHost({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('netpouch/desktop');
  final MethodChannel _channel;
  bool _disposed = false;
  @override
  Future<bool> initialize(
    Future<void> Function() requestExit,
    void Function(bool) availabilityChanged,
  ) async {
    _channel.setMethodCallHandler((call) async {
      if (!_disposed && call.method == 'requestExit') await requestExit();
      if (!_disposed &&
          call.method == 'availabilityChanged' &&
          call.arguments is bool) {
        availabilityChanged(call.arguments as bool);
      }
    });
    try {
      return await _channel.invokeMethod<bool>('initialize') == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> completeExit() => _channel.invokeMethod<void>('completeExit');
  @override
  Future<void> cancelExit() => _channel.invokeMethod<void>('cancelExit');
  @override
  void dispose() {
    _disposed = true;
    _channel.setMethodCallHandler(null);
  }
}
