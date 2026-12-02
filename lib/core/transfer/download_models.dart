/// 下载错误只携带中文说明，底层异常供本机诊断，不返回提供方路径。
class DownloadException implements Exception {
  const DownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 取消会主动关闭 HTTP 连接；正在进行的磁盘操作在返回后检查取消状态。
class TransferCancellation {
  bool _cancelled = false;
  bool _paused = false;
  final _listeners = <void Function()>{};
  bool get isCancelled => _cancelled;
  bool get isPaused => _paused;
  void pause() {
    if (_cancelled) return;
    _paused = true;
    cancel();
  }

  void Function() listen(void Function() callback) {
    if (_cancelled) {
      callback();
      return () {};
    }
    _listeners.add(callback);
    return () => _listeners.remove(callback);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final callback in _listeners.toList()) {
      callback();
    }
    _listeners.clear();
  }

  void check() {
    if (_cancelled) throw DownloadException(_paused ? '下载已暂停' : '下载已取消');
  }
}

/// 单次成功接收或恢复提交后的结果；完整历史由独立记录器负责。
class DownloadReceipt {
  const DownloadReceipt({
    required this.path,
    required this.sizeBytes,
    required this.sha256Hex,
  });
  final String path;
  final int sizeBytes;
  final String sha256Hex;
}

/// 发送与接收共用固定字段，不允许远端指定本机文件路径。
abstract final class FileTransferProtocol {
  static const terminalHeader = 'x-netpouch-terminal-id';
  static const versionHeader = 'x-netpouch-file-version';
  static const sizeHeader = 'x-netpouch-file-size';
  // 兼容旧端的可选关联字段，不用于身份认证，也不包含本机路径。
  static const requesterHeader = 'x-netpouch-requester-id';
  static const taskHeader = 'x-netpouch-transfer-id';
  static const attemptHeader = 'x-netpouch-attempt-id';
  static String etag(String digest) => '"sha256:$digest"';
}
