import '../models/source_file_snapshot.dart';
import '../models/shared_file.dart';
import 'shared_files_repository.dart';
import 'source_file_inspector.dart';

/// 只按已登记的共享 ID 查找本机引用，不接受远端直接指定文件路径。
/// 检查期间撤销或重新登记的结果必须作废，不能恢复已撤销文件的可用状态。
class SharedSourceInspector {
  SharedSourceInspector({required this.repository, required this.inspector});
  final SharedFilesRepository repository;
  final SourceFileInspector inspector;

  Future<SourceFileSnapshot> inspect(
    String shareId, {
    SourceInspectionCancellation? cancellation,
  }) async {
    final token = repository.registrationToken(shareId);
    SharedFile? file;
    for (final entry in repository.files) {
      if (entry.shareId == shareId) {
        file = entry;
        break;
      }
    }
    if (file == null || token == null) {
      throw const SourceFileInspectionException(SourceFileIssue.notShared);
    }
    final snapshot = await inspector.inspect(file, cancellation: cancellation);
    if (!identical(token, repository.registrationToken(shareId))) {
      throw const SourceFileInspectionException(SourceFileIssue.notShared);
    }
    return snapshot;
  }
}
