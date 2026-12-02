/// 容量是查询瞬间当前用户可用的字节，不代表预留或保证后续写入成功。
abstract interface class DownloadDiskSpace {
  Future<int> availableBytes(String directory);
}

/// 可选保存能力；未接入的平台不可用模拟值冒充真实可用空间。
abstract interface class DownloadCapacityGuard {
  Future<void> ensureCapacity(String destination, int additionalBytes);
}
