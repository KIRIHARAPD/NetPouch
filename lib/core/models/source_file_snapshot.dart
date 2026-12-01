import 'shared_file.dart';

/// 实际读取内容的版本，与清单中暂用的随机登记版本分开。
/// 字节数与 SHA-256 用于一致性检查，不提供对端身份认证。
class FileContentVersion {
  FileContentVersion({required this.sizeBytes, required this.sha256Hex}) {
    if (sizeBytes < 0 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256Hex)) {
      throw const FormatException('文件内容版本无效');
    }
  }
  final int sizeBytes;
  final String sha256Hex;
  String get token => 'sha256:$sha256Hex';

  @override
  bool operator ==(Object other) =>
      other is FileContentVersion &&
      other.sizeBytes == sizeBytes &&
      other.sha256Hex == sha256Hex;
  @override
  int get hashCode => Object.hash(sizeBytes, sha256Hex);
}

/// 文件路径当前可观察到的元数据，不作为操作系统文件身份或内容摘要。
class SourceFileStamp {
  SourceFileStamp({
    required this.sizeBytes,
    required DateTime modifiedAt,
    required DateTime changedAt,
  }) : modifiedAt = modifiedAt.toUtc(),
       changedAt = changedAt.toUtc() {
    if (sizeBytes < 0) throw const FormatException('源文件大小无效');
  }
  final int sizeBytes;
  final DateTime modifiedAt;
  final DateTime changedAt;

  bool matches(SourceFileStamp other) =>
      sizeBytes == other.sizeBytes &&
      modifiedAt == other.modifiedAt &&
      changedAt == other.changedAt;
}

/// 某次检查的结果，只供本机使用，source 中的路径不能直接对外序列化。
/// 检查结束后文件仍可能变化，发送及接收阶段必须再次核对实际内容。
class SourceFileSnapshot {
  SourceFileSnapshot({
    required this.source,
    required this.contentVersion,
    required this.stamp,
    required DateTime checkedAt,
  }) : checkedAt = checkedAt.toUtc();
  final SharedFile source;
  final FileContentVersion contentVersion;
  final SourceFileStamp stamp;
  final DateTime checkedAt;
}

enum SourceFileIssue {
  unavailable,
  notRegularFile,
  changedDuringRead,
  cancelled,
  notShared,
}

/// 中文消息不包含本机路径，底层原因单独保留供本机诊断。
class SourceFileInspectionException implements Exception {
  const SourceFileInspectionException(this.issue, {this.cause});
  final SourceFileIssue issue;
  final Object? cause;
  String get message => switch (issue) {
    SourceFileIssue.unavailable => '无法读取源文件，请确认文件仍存在且具有读取权限',
    SourceFileIssue.notRegularFile => '源文件已不再是普通文件',
    SourceFileIssue.changedDuringRead => '检查期间源文件发生变化，请重试',
    SourceFileIssue.cancelled => '源文件检查已取消',
    SourceFileIssue.notShared => '文件已停止共享或共享记录不存在',
  };
  @override
  String toString() => message;
}

/// 在异步文件操作之间协作取消，不承诺中断已经进入系统的阻塞读取。
class SourceInspectionCancellation {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}
