import 'package:flutter/services.dart';

import '../core/ports/desktop_host.dart';

/// 复用 runner 内的 Windows 托盘，通过单一通道请求有序退出，不新增原生插件。
class WindowsDesktopHost implements DesktopHost {
  WindowsDesktopHost({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('netpouch/desktop');
  final MethodChannel _channel;
  bool _disposed = false;
  @override
  Future<bool> claimInstance(String directory) async {
    try {
      final primary = await _channel.invokeMethod<Object?>(
        'claimInstance',
        directory,
      );
      if (primary is! bool) {
        throw const DesktopInstanceException('无法确认已有实例状态，请重试');
      }
      return primary;
    } on MissingPluginException {
      // 旧 runner 或测试环境没有协调方法时，保留原有身份文件锁，绝不跳过数据保护。
      return true;
    } on PlatformException catch (error) {
      throw DesktopInstanceException(
        error.code == 'instance_busy'
            ? '已有 NetPouch 尚未就绪、正在退出或未响应，请稍后重试'
            : '无法建立单实例协调，请检查应用数据目录后重试',
      );
    }
  }

  @override
  Future<void> showWindow() async {
    try {
      await _channel.invokeMethod<void>('showWindow');
    } on MissingPluginException {
      /* 旧 runner 已自行显示首帧。 */
    }
  }

  @override
  Future<void> beginExit() async {
    try {
      await _channel.invokeMethod<void>('beginExit');
    } on MissingPluginException {
      /* 旧 runner 仍使用既有身份锁。 */
    }
  }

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
