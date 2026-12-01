import '../transfer/download_checkpoint.dart';

/// 接收端只写用户明确选定的位置，提供方文件名不参与路径拼接。
abstract interface class DownloadTargetFactory {
  Future<DownloadTarget> create(String destination);
}

/// 内容先写临时文件；只有校验通过才允许提交，失败或取消时清理临时内容。
abstract interface class DownloadTarget {
  Future<void> write(List<int> bytes);
  Future<void> commit({required void Function() checkCancelled});
  Future<void> abort();
}

/// 暂停时刷新并关闭句柄，继续前核对长度与前缀摘要。
abstract interface class ResumableDownloadTarget implements DownloadTarget {
  Future<void> suspend();
  Future<int> length();
  Stream<List<int>> readPartial();
  Future<void> reopen(int expectedLength);
}

/// 可持久恢复的目标只暴露目录引用，不让传输服务自行解析或删除本机路径。
abstract interface class PersistentDownloadTarget
    implements ResumableDownloadTarget {
  String get temporaryId;
  String get parentPath;

  /// 刷新内容后才可持久化偏移，不关闭顺序接收句柄。
  Future<void> flush();
}

/// 返回空值表示已核验提交后的目标文件；异常记录不得触发路径清理。
abstract interface class PersistentDownloadTargetFactory
    implements DownloadTargetFactory {
  Future<PersistentDownloadTarget?> restore(DownloadCheckpoint checkpoint);
}
