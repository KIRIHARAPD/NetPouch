import 'dart:convert';
import 'dart:io';

import '../core/ports/notification_host.dart';

/// 独立保存通知授权，旧版本缺失时关闭；损坏或未知版本不擅自开启或覆盖。
class NotificationSettingsJsonStore implements NotificationSettingsStore {
  NotificationSettingsJsonStore(this.file);
  final File file;
  @override
  Future<bool> load() async {
    final bytes = <int>[];
    try {
      await for (final chunk in file.openRead()) {
        if (bytes.length + chunk.length > 1024) {
          throw const FormatException('通知设置超过容量限制');
        }
        bytes.addAll(chunk);
      }
    } on PathNotFoundException {
      return false;
    }
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Map<String, dynamic> ||
        data['version'] is! int ||
        data['version'] != 1 ||
        data['enabled'] is! bool) {
      throw const FormatException('通知设置格式无效');
    }
    return data['enabled'] as bool;
  }

  @override
  Future<void> save(bool enabled) async {
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({'version': 1, 'enabled': enabled}),
      flush: true,
    );
    await temporary.rename(file.path);
  }
}
