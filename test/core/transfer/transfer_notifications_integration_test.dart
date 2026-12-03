import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/app/transfer_notifications.dart';
import 'package:netpouch/features/settings/notification_settings.dart';

import '../../app/transfer_notifications_test.dart';
import 'transfer_history_integration_test.dart' show HistoryWireHarness;

void main() {
  test('真实双向收发只在最终保存和数据发送后通知，提供方不声称对方已保存', () async {
    final h = await HistoryWireHarness.start(size: 3);
    final receiver = NoticeHost(), sender = NoticeHost();
    final inSettings = NotificationSettings(NoticeStore()..value = true);
    final outSettings = NotificationSettings(NoticeStore()..value = true);
    await inSettings.restore();
    await outSettings.restore();
    final incoming = TransferNotifications(
      history: h.receiver,
      settings: inSettings,
      host: receiver,
    );
    final outgoing = TransferNotifications(
      history: h.sender,
      settings: outSettings,
      host: sender,
    );
    try {
      await incoming.start();
      await outgoing.start();
      await h.service.download(h.peer, h.file, destination: h.destination);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(receiver.sent.single.$2, '文件已保存');
      expect(sender.sent.single.$2, '文件数据已发送');
      expect(
        receiver.sent.single.$1,
        h.receiver.records.singleWhere((r) => r.isFileSaved).id,
      );
    } finally {
      await incoming.close();
      await outgoing.close();
      await h.close();
    }
  });
}
