/// 桌面外壳只处理托盘和窗口，业务清理完成后才能真正销毁窗口。
abstract interface class DesktopHost {
  Future<bool> initialize(
    Future<void> Function() requestExit,
    void Function(bool) availabilityChanged,
  );
  Future<void> completeExit();
  Future<void> cancelExit();
  void dispose();
}
