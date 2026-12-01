import '../transfer/download_checkpoint.dart';

/// 实现须完整保存新快照后再替换旧数据，失败时保留可恢复的旧检查点。
abstract interface class DownloadCheckpointsStore {
  Future<List<DownloadCheckpoint>> load();
  Future<void> save(List<DownloadCheckpoint> checkpoints);
}
