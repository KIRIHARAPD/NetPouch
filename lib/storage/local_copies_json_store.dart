import 'dart:convert';
import 'dart:io';

import '../core/models/local_copy.dart';
import '../core/ports/local_copies_store.dart';
import '../core/transfer/local_copies_repository.dart';

/// 与其他本机清单共用应用数据目录；有界读取，损坏或未知版本拒绝自动修复。
class LocalCopiesJsonStore implements LocalCopiesStore {
  LocalCopiesJsonStore(this.file);
  final File file;
  static const maxBytes = 8 * 1024 * 1024;

  @override
  Future<List<LocalCopy>> load() async {
    final bytes = <int>[];
    try {
      await for (final chunk in file.openRead()) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const FormatException('本地副本基线超过大小上限');
        }
        bytes.addAll(chunk);
      }
    } on PathNotFoundException {
      return [];
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic> ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['copies'] is! List ||
        (value['copies'] as List).length > LocalCopiesRepository.maxCopies) {
      throw const FormatException('本地副本基线格式或版本不受支持');
    }
    final copies = (value['copies'] as List).map(LocalCopy.fromJson).toList();
    LocalCopiesRepository.validate(copies);
    return copies;
  }

  @override
  Future<void> save(List<LocalCopy> copies) async {
    LocalCopiesRepository.validate(copies);
    final bytes = utf8.encode(
      jsonEncode({
        'version': 1,
        'copies': copies.map((c) => c.toJson()).toList(),
      }),
    );
    if (bytes.length > maxBytes) throw const FormatException('本地副本基线超过大小上限');
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
  }
}
