import '../models/local_copy.dart';

/// 基线保存成功后才发布；失败不能用当前文件反向重建或覆盖接收时的摘要。
abstract interface class LocalCopiesStore {
  Future<List<LocalCopy>> load();
  Future<void> save(List<LocalCopy> copies);
}
