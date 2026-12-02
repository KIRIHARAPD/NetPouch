import 'dart:convert';
import 'dart:io';

import '../core/models/subscription_update.dart';
import '../core/ports/subscription_updates_store.dart';
import '../core/subscriptions/subscription_updates_repository.dart';

/// 独立的小型恢复清单；损坏不覆盖，接收进度仍由原下载检查点管理。
class SubscriptionUpdatesJsonStore implements SubscriptionUpdatesStore {
  SubscriptionUpdatesJsonStore(this.file);
  final File file;
  static const maxBytes = 1024 * 1024;
  @override
  Future<List<SubscriptionUpdate>> load() async {
    final bytes = <int>[];
    try {
      await for (final chunk in file.openRead()) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const FormatException('新版另存清单超过大小上限');
        }
        bytes.addAll(chunk);
      }
    } on PathNotFoundException {
      return [];
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic> ||
        value['version'] is! int ||
        ![1, 2].contains(value['version']) ||
        value['updates'] is! List ||
        (value['updates'] as List).length >
            SubscriptionUpdatesRepository.maxUpdates) {
      throw const FormatException('新版另存清单格式或版本不受支持');
    }
    final updates = (value['updates'] as List)
        .map(SubscriptionUpdate.fromJson)
        .toList();
    if (value['version'] == 1 && updates.any((u) => u.replacement != null)) {
      throw const FormatException('旧版更新清单不能包含覆盖意图');
    }
    SubscriptionUpdatesRepository.validate(updates);
    return updates;
  }

  @override
  Future<void> save(List<SubscriptionUpdate> updates) async {
    SubscriptionUpdatesRepository.validate(updates);
    final bytes = utf8.encode(
      jsonEncode({
        'version': 2,
        'updates': updates.map((u) => u.toJson()).toList(),
      }),
    );
    if (bytes.length > maxBytes) throw const FormatException('新版另存清单超过大小上限');
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
  }
}
