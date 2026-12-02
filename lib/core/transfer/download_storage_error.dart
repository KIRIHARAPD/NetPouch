import 'download_models.dart';

enum DownloadStorageIssue {
  diskFull,
  permissionDenied,
  fileBusy,
  targetExists,
  pathUnavailable,
  readOnly,
  unknown,
}

enum DownloadStorageStage {
  capacity,
  prepare,
  read,
  write,
  checkpoint,
  commit,
  cleanup,
}

/// 存储错误只向界面提供中文操作建议，系统码留作诊断，不暴露底层路径或外语消息。
class DownloadStorageException extends DownloadException {
  DownloadStorageException(this.issue, this.stage, {this.osErrorCode})
    : super('${_stage(stage)}失败：${_advice(issue)}');
  final DownloadStorageIssue issue;
  final DownloadStorageStage stage;
  final int? osErrorCode;

  static String _stage(DownloadStorageStage stage) => switch (stage) {
    DownloadStorageStage.capacity => '检查磁盘空间',
    DownloadStorageStage.prepare => '准备保存位置',
    DownloadStorageStage.read => '读取临时文件',
    DownloadStorageStage.write => '写入临时文件',
    DownloadStorageStage.checkpoint => '保存下载进度',
    DownloadStorageStage.commit => '保存文件',
    DownloadStorageStage.cleanup => '清理临时文件',
  };
  static String _advice(DownloadStorageIssue issue) => switch (issue) {
    DownloadStorageIssue.diskFull => '磁盘可用空间不足，请释放空间或另选保存位置',
    DownloadStorageIssue.permissionDenied => '没有访问权限，请检查权限或另选保存位置',
    DownloadStorageIssue.fileBusy => '文件或目录被占用，请关闭占用程序后重试',
    DownloadStorageIssue.targetExists => '目标文件已存在，请另选文件名',
    DownloadStorageIssue.pathUnavailable => '保存位置不存在或已失效，请重新选择',
    DownloadStorageIssue.readOnly => '保存位置为只读，请另选保存位置',
    DownloadStorageIssue.unknown => '无法访问保存位置，请检查后重试',
  };
}
