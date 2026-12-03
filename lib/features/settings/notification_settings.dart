import 'package:flutter/foundation.dart';

import '../../core/ports/notification_host.dart';

/// 保存成功才改变开关；读取失败保持关闭和只读，正常退出等待已接纳的保存。
class NotificationSettings extends ChangeNotifier {
  NotificationSettings(this.store);
  final NotificationSettingsStore store;
  bool enabled = false, saving = false, writable = true;
  bool _closed = false;
  Future<void>? _pending;
  Future<void>? _closing;
  String? error;
  Future<void> restore() async {
    try {
      enabled = await store.load();
    } catch (_) {
      enabled = false;
      writable = false;
      error = '无法读取通知设置，原文件已保留，通知保持关闭';
    }
  }

  Future<void> setEnabled(bool value) {
    if (_closed || saving || !writable || value == enabled) {
      return Future.value();
    }
    return _pending = _save(value);
  }

  Future<void> _save(bool value) async {
    saving = true;
    error = null;
    notifyListeners();
    try {
      await store.save(value);
      enabled = value;
    } catch (_) {
      error = '无法保存通知设置，请重试';
    } finally {
      saving = false;
      if (!_closed) notifyListeners();
    }
  }

  Future<void> close() => _closing ??= () async {
    _closed = true;
    final pending = _pending;
    if (pending != null) await pending;
    super.dispose();
  }();
}
