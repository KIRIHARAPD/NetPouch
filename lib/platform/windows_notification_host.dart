import 'dart:async';

import 'package:flutter/services.dart';

import '../core/models/terminal_identity.dart';
import '../core/ports/notification_host.dart';

/// 独立通知通道，缺失原生实现时保持不可用，不能伪造通知已发送。
class WindowsNotificationHost implements NotificationHost {
  WindowsNotificationHost({MethodChannel? channel})
    : channel = channel ?? const MethodChannel('netpouch/notifications');
  final MethodChannel channel;
  final _events = StreamController<NoticeEvent>.broadcast();
  @override
  Stream<NoticeEvent> get events => _events.stream;
  @override
  Future<bool> initialize() async {
    channel.setMethodCallHandler((call) async {
      if (_events.isClosed) return;
      if (call.method == 'unavailable') {
        _events.add(const NoticeEvent(null, unavailable: true));
        return;
      }
      final data = call.arguments;
      if (call.method == 'finished' &&
          data is Map &&
          data['id'] is String &&
          TerminalIdentity.isValidId(data['id'] as String) &&
          data['clicked'] is bool) {
        _events.add(
          NoticeEvent(data['id'] as String, clicked: data['clicked'] as bool),
        );
      }
    });
    try {
      return await channel.invokeMethod<bool>('initialize') == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<NoticeDelivery> show(String id, String title, String body) async {
    try {
      final result = await channel.invokeMethod<String>('show', {
        'id': id,
        'title': title,
        'body': body,
      });
      return NoticeDelivery.values.firstWhere(
        (v) => v.name == result,
        orElse: () => NoticeDelivery.failed,
      );
    } catch (_) {
      return NoticeDelivery.failed;
    }
  }

  @override
  Future<void> clear() async {
    try {
      await channel.invokeMethod<void>('clear');
    } catch (_) {
      /* 撤回失败不改变传输结果。 */
    }
  }

  @override
  void dispose() {
    channel.setMethodCallHandler(null);
    unawaited(_events.close());
  }
}
