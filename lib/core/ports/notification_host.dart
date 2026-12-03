import 'dart:async';

// shown 只表示系统接口已接纳；是否展示仍由 Windows 的通知设置和安静时段决定。
enum NoticeDelivery { shown, skipped, busy, unavailable, failed }

/// 通知只携带本机历史记录 ID，点击不能直接打开文件或发起传输。
class NoticeEvent {
  const NoticeEvent(this.id, {this.clicked = false, this.unavailable = false});
  final String? id;
  final bool clicked, unavailable;
}

abstract interface class NotificationHost {
  Stream<NoticeEvent> get events;
  Future<bool> initialize();
  Future<NoticeDelivery> show(String id, String title, String body);
  Future<void> clear();
  void dispose();
}

abstract interface class NotificationSettingsStore {
  Future<bool> load();
  Future<void> save(bool enabled);
}
