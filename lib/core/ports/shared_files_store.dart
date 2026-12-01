import '../models/shared_file.dart';

/// 共享仓库的存储边界，核心逻辑不依赖 JSON 文件或平台目录。
abstract interface class SharedFilesStore {
  Future<List<SharedFile>> load();
  Future<void> save(List<SharedFile> files);
}
