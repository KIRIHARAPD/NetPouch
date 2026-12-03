import 'package:material_ui/material_ui.dart';

import '../../app/transfer_notifications.dart';

/// 开关只控制未来的后台提示，错误就地显示，不给设置首页添加说明段落。
class NotificationSettingsPanel extends StatelessWidget {
  const NotificationSettingsPanel({required this.notifications, super.key});
  final TransferNotifications notifications;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: notifications,
    builder: (context, _) {
      final settings = notifications.settings;
      final error =
          settings.error ??
          notifications.warning ??
          (!notifications.available ? '系统通知暂不可用' : null);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(child: Text('后台传输通知')),
              Switch(
                value: settings.enabled,
                onChanged:
                    settings.writable &&
                        !settings.saving &&
                        (notifications.available || settings.enabled)
                    ? settings.setEnabled
                    : null,
              ),
            ],
          ),
          if (error != null) Text(error, style: const TextStyle(fontSize: 12)),
        ],
      );
    },
  );
}
