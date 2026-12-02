import 'dart:convert';
import 'dart:io';

import '../core/models/transfer_record.dart';
import '../core/ports/transfer_history_store.dart';

/// 有界历史快照，缺失视为初次使用，损坏或未知版本不覆盖；上层明确禁止自动删旧记录。
class TransferHistoryJsonStore implements TransferHistoryStore {
  TransferHistoryJsonStore(this.file);
  final File file;
  static const maxBytes = 16 * 1024 * 1024;
  @override
  Future<List<TransferRecord>> load() async {
    final bytes = <int>[];
    try {
      await for (final chunk in file.openRead()) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const FormatException('传输历史超过容量上限');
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
        value['records'] is! List ||
        (value['records'] as List).length > 10000) {
      throw const FormatException('传输历史格式或版本不受支持');
    }
    final records = (value['records'] as List)
        .map(TransferRecord.fromJson)
        .toList();
    _validate(records);
    return records;
  }

  void _validate(List<TransferRecord> records) {
    if (records.length > 10000 ||
        records.map((r) => r.id).toSet().length != records.length) {
      throw const FormatException('传输历史重复或超过数量上限');
    }
  }

  @override
  Future<void> save(List<TransferRecord> records) async {
    _validate(records);
    final bytes = utf8.encode(
      jsonEncode({
        'version': 1,
        'records': records.map((r) => r.toJson()).toList(),
      }),
    );
    if (bytes.length > maxBytes) throw const FormatException('传输历史超过容量上限');
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
  }
}
