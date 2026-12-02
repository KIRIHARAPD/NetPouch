import 'dart:convert';
import 'dart:io';

import '../core/ports/download_checkpoints_store.dart';
import '../core/transfer/download_checkpoint.dart';
import '../core/transfer/download_storage_error.dart';
import '../platform/windows_download_storage.dart';

/// 检查点独立于订阅，最多八项；读取损坏时拒绝覆盖，也不据记录直接删除文件。
class DownloadCheckpointsJsonStore implements DownloadCheckpointsStore {
  DownloadCheckpointsJsonStore(this.file);
  final File file;
  static const maxBytes = 1024 * 1024;

  void _validate(List<DownloadCheckpoint> records) {
    if (records.length > 8 ||
        records.map((r) => r.key).toSet().length != records.length ||
        records.map((r) => (r.parentPath, r.temporaryId)).toSet().length !=
            records.length) {
      throw const FormatException('下载检查点重复或超过数量上限');
    }
  }

  @override
  Future<List<DownloadCheckpoint>> load() async {
    final bytes = <int>[];
    try {
      await for (final chunk in file.openRead()) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const FormatException('下载检查点超过大小上限');
        }
        bytes.addAll(chunk);
      }
    } on PathNotFoundException {
      return [];
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic> ||
        ![1, 2, 3, 4].contains(value['version']) ||
        value['version'] is! int ||
        value['downloads'] is! List ||
        (value['downloads'] as List).length > 8) {
      throw const FormatException('下载检查点格式或版本不受支持');
    }
    final records = (value['downloads'] as List)
        .map(DownloadCheckpoint.fromJson)
        .toList();
    _validate(records);
    return records;
  }

  @override
  Future<void> save(List<DownloadCheckpoint> checkpoints) =>
      withDownloadStorage(
        DownloadStorageStage.checkpoint,
        () => _save(checkpoints),
      );
  Future<void> _save(List<DownloadCheckpoint> checkpoints) async {
    _validate(checkpoints);
    final bytes = utf8.encode(
      jsonEncode({
        'version': 4,
        'downloads': checkpoints.map((r) => r.toJson()).toList(),
      }),
    );
    if (bytes.length > maxBytes) throw const FormatException('下载检查点超过大小上限');
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
  }
}
