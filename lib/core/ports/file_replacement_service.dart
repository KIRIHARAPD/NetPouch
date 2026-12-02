import '../models/file_replacement.dart';
import '../models/source_file_snapshot.dart';
import '../transfer/download_models.dart';

/// 覆盖只在显式确认后执行；恢复识别和旧文件恢复不得覆盖新出现的其他文件。
abstract interface class FileReplacementService {
  Future<ReplacementApproval> inspect(
    String target,
    TransferCancellation token,
  );
  Future<FileReplacement> prepare(
    ReplacementApproval approval,
    TransferCancellation token,
  );
  Future<DownloadReceipt?> installed(
    FileReplacement plan,
    FileContentVersion incoming,
    TransferCancellation token,
  );
  Future<DownloadReceipt> replace(
    FileReplacement plan,
    FileContentVersion incoming,
    ReplacementApproval? approval,
    TransferCancellation token, {
    required void Function() checkCurrent,
  });
  Future<void> discardEmpty(FileReplacement plan);
}
