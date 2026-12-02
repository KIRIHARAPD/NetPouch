/// 平台监听只返回已登记的共享 ID，不把本机路径带入网络或界面状态。
/// 事件是重新检查的提示，不能代替摘要、元数据和传输版本条件。
abstract interface class SourceFileWatcher {
  Stream<Set<String>> get changes;
  void update(Map<String, String> paths);
  Future<void> close();
}
