import 'dart:convert';
import 'dart:io';

import '../core/models/file_subscription.dart';
import '../core/ports/subscriptions_store.dart';
import '../core/subscriptions/subscriptions_repository.dart';

/// 与共享清单处于同一应用数据目录，文件缺失视为首次使用，损坏不覆盖。
/// 读写有大小与条数上限，临时文件完整刷新后才替换旧清单。
class SubscriptionsJsonStore implements SubscriptionsStore {
  SubscriptionsJsonStore(this.file);
  final File file;
  static const maxBytes = 4 * 1024 * 1024;

  @override
  Future<List<FileSubscription>> load() async {
    final bytes = <int>[];
    try {
      await for (final chunk in file.openRead()) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const FormatException('订阅清单超过大小上限');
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
        value['subscriptions'] is! List ||
        (value['subscriptions'] as List).length >
            SubscriptionsRepository.maxSubscriptions) {
      throw const FormatException('订阅清单格式或版本不受支持');
    }
    final result = (value['subscriptions'] as List)
        .map(FileSubscription.fromJson)
        .toList();
    _validate(result);
    return result;
  }

  void _validate(List<FileSubscription> subscriptions) {
    if (subscriptions.length > SubscriptionsRepository.maxSubscriptions ||
        subscriptions.map((s) => s.key).toSet().length !=
            subscriptions.length) {
      throw const FormatException('订阅清单记录重复或超过数量上限');
    }
  }

  @override
  Future<void> save(List<FileSubscription> subscriptions) async {
    _validate(subscriptions);
    final bytes = utf8.encode(
      jsonEncode({
        'version': 1,
        'subscriptions': subscriptions.map((s) => s.toJson()).toList(),
      }),
    );
    if (bytes.length > maxBytes) throw const FormatException('订阅清单超过大小上限');
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
  }
}
