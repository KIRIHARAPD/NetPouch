import 'dart:io';

import '../models/local_copy.dart';
import '../ports/local_copies_store.dart';
import 'download_models.dart';

/// 串行持久化接收基线，同一版本另存到多个路径时保留各自记录。
/// 检查结果不写入基线，重启后必须重新检查实际内容。
class LocalCopiesRepository {
  LocalCopiesRepository(this.store);
  final LocalCopiesStore store;
  static const maxCopies = 10000;
  List<LocalCopy> _copies = [];
  Future<void> _saving = Future.value();
  bool _restored = false;

  Future<void> restore() async {
    if (_restored) return;
    final copies = await store.load();
    validate(copies);
    _copies = copies;
    _restored = true;
  }

  static void validate(List<LocalCopy> copies) {
    if (copies.length > maxCopies ||
        copies.map((c) => c.key).toSet().length != copies.length) {
      throw const FormatException('本地副本基线重复或超过数量上限');
    }
  }

  LocalCopy? latest(String terminalId, String shareId, String version) {
    for (final copy in _copies.reversed) {
      if (copy.sourceKey == (terminalId, shareId, version)) return copy;
    }
    return null;
  }

  Future<void> record((String, String, String) key, DownloadReceipt receipt) {
    final operation = _saving.then((_) async {
      if (!_restored) throw StateError('本地副本基线尚未恢复');
      final copy = LocalCopy(
        terminalId: key.$1,
        shareId: key.$2,
        version: key.$3,
        path: File(receipt.path).absolute.path,
        sizeBytes: receipt.sizeBytes,
        sha256Hex: receipt.sha256Hex,
      );
      final next = _copies.where((c) => c.key != copy.key).toList()..add(copy);
      validate(next);
      await store.save(List.unmodifiable(next));
      _copies = next;
    });
    _saving = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return operation;
  }
}
