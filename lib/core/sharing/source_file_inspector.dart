import 'package:crypto/crypto.dart';

import '../models/shared_file.dart';
import '../models/source_file_snapshot.dart';
import '../ports/source_file_access.dart';

class _DigestResult implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// 固定大小分块计算摘要，不把整个文件加载到内存或复制为发送副本。
/// 对比打开前、打开后与读取后的元数据，但不能把这种检查当作原子快照。
class SourceFileInspector {
  SourceFileInspector({
    required this.access,
    this.blockSize = 64 * 1024,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (blockSize < 1 || blockSize > 1024 * 1024) {
      throw ArgumentError('检查分块大小须在 1 字节至 1 MiB 之间');
    }
  }
  final SourceFileAccess access;
  final int blockSize;
  final DateTime Function() _clock;

  Future<SourceFileSnapshot> inspect(
    SharedFile file, {
    SourceInspectionCancellation? cancellation,
  }) async {
    void checkCancellation() {
      if (cancellation?.isCancelled ?? false) {
        throw const SourceFileInspectionException(SourceFileIssue.cancelled);
      }
    }

    void unchanged(SourceFileStamp expected, SourceFileStamp actual) {
      if (!expected.matches(actual)) {
        throw const SourceFileInspectionException(
          SourceFileIssue.changedDuringRead,
        );
      }
    }

    checkCancellation();
    final before = await access.probe(file.path);
    checkCancellation();
    final reader = await access.open(file.path);
    Object? failure;
    try {
      checkCancellation();
      unchanged(before, await access.probe(file.path));
      checkCancellation();
      final result = _DigestResult();
      final hash = sha256.startChunkedConversion(result);
      var count = 0;
      while (true) {
        // 最多读取初始长度再加一个字节，持续增长的文件不能无限占用检查。
        final remaining = before.sizeBytes - count;
        final limit = remaining >= blockSize ? blockSize : remaining + 1;
        final bytes = await reader.read(limit);
        checkCancellation();
        if (bytes.length > limit) throw StateError('文件读取适配器超过请求的分块上限');
        if (bytes.isEmpty) break;
        count += bytes.length;
        if (count > before.sizeBytes) {
          throw const SourceFileInspectionException(
            SourceFileIssue.changedDuringRead,
          );
        }
        hash.add(bytes);
      }
      final after = await access.probe(file.path);
      checkCancellation();
      unchanged(before, after);
      if (count != before.sizeBytes) {
        throw const SourceFileInspectionException(
          SourceFileIssue.changedDuringRead,
        );
      }
      hash.close();
      return SourceFileSnapshot(
        source: file,
        stamp: after,
        contentVersion: FileContentVersion(
          sizeBytes: count,
          sha256Hex: result.value!.toString(),
        ),
        checkedAt: _clock(),
      );
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      try {
        await reader.close();
      } catch (_) {
        // 清理异常不能掩盖原检查失败；检查成功但关闭失败时仍向调用方报错。
        if (failure == null) rethrow;
      }
      if (failure == null) checkCancellation();
    }
  }
}
