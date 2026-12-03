/// 桌面外壳只处理托盘和窗口，业务清理完成后才能真正销毁窗口。
abstract interface class DesktopHost {
  /// 返回 false 表示已激活同目录的现有实例，当前启动不能继续读取或修改身份。
  Future<bool> claimInstance(String directory);
  Future<void> showWindow();
  Future<void> beginExit();
  Future<bool> initialize(
    Future<void> Function() requestExit,
    void Function(bool) availabilityChanged,
  );
  Future<void> completeExit();
  Future<void> cancelExit();
  void dispose();
}

class DesktopInstanceException implements Exception {
  const DesktopInstanceException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 仅用于终止当前启动流程，不作为需要用户修复的数据错误。
class ExistingInstanceActivated implements Exception {}
