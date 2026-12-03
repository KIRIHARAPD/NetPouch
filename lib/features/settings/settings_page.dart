import 'package:material_ui/material_ui.dart';

import '../../app/app_theme.dart';
import '../../core/terminal/terminal_identity_repository.dart';
import '../../core/transfer/transfer_history_repository.dart';
import 'settings_view_model.dart';
import 'transfer_history_panel.dart';
import '../../app/transfer_notifications.dart';
import 'notification_settings_panel.dart';

/// 展示名称表单与完整终端 ID，控制器保留尚未保存的用户输入。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    required this.terminalRepository,
    this.history,
    this.onExit,
    this.exiting = false,
    this.desktopWarning,
    this.notifications,
    this.historyRecordId,
    this.historySelection = 0,
    super.key,
  });
  final TerminalIdentityRepository terminalRepository;
  final TransferHistoryRepository? history;
  final Future<void> Function()? onExit;
  final bool exiting;
  final String? desktopWarning;
  final TransferNotifications? notifications;
  final String? historyRecordId;
  final int historySelection;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final _viewModel = SettingsViewModel(
    terminalRepository: widget.terminalRepository,
  );
  late final _nameController = TextEditingController(
    text: _viewModel.identity.name,
  );

  Future<void> _saveName() async {
    if (await _viewModel.saveName(_nameController.text) && mounted) {
      _nameController.text = _viewModel.identity.name;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('终端名称已保存')));
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        return ListenableBuilder(
          listenable: _viewModel,
          builder: (context, child) => SingleChildScrollView(
            key: const PageStorageKey('settings-scroll'),
            padding: EdgeInsets.all(compact ? 12 : 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('设置', style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 18),
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: AppColors.border),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Flex(
                          direction: compact ? Axis.vertical : Axis.horizontal,
                          crossAxisAlignment: compact
                              ? CrossAxisAlignment.stretch
                              : CrossAxisAlignment.center,
                          children: [
                            if (compact)
                              const Text(
                                '终端名称',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              )
                            else
                              const Expanded(
                                child: Text(
                                  '终端名称',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            SizedBox(
                              width: compact ? 0 : 24,
                              height: compact ? 12 : 0,
                            ),
                            SizedBox(
                              width: compact ? null : 350,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _nameController,
                                      enabled: !_viewModel.saving,
                                      style: const TextStyle(fontSize: 13),
                                      onSubmitted: (_) => _saveName(),
                                      decoration: InputDecoration(
                                        isDense: true,
                                        labelText: null,
                                        hintText: '终端名称',
                                        errorText: _viewModel.error,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 10,
                                            ),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  ValueListenableBuilder<TextEditingValue>(
                                    valueListenable: _nameController,
                                    builder: (context, value, child) =>
                                        SizedBox(
                                          height: 38,
                                          child: FilledButton(
                                            onPressed:
                                                _viewModel.saving ||
                                                    value.text.trim() ==
                                                        _viewModel.identity.name
                                                ? null
                                                : _saveName,
                                            child: const Text('保存'),
                                          ),
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Flex(
                          direction: compact ? Axis.vertical : Axis.horizontal,
                          crossAxisAlignment: compact
                              ? CrossAxisAlignment.stretch
                              : CrossAxisAlignment.center,
                          children: [
                            if (compact)
                              const Text(
                                '终端 ID',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              )
                            else
                              const Expanded(
                                child: Text(
                                  '终端 ID',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            SizedBox(
                              width: compact ? 0 : 24,
                              height: compact ? 10 : 0,
                            ),
                            SelectableText(
                              _viewModel.identity.terminalId,
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppColors.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.notifications != null) ...[
                  const SizedBox(height: 18),
                  NotificationSettingsPanel(
                    notifications: widget.notifications!,
                  ),
                ],
                if (widget.history != null) ...[
                  const SizedBox(height: 18),
                  TransferHistoryPanel(
                    repository: widget.history!,
                    recordId: widget.historyRecordId,
                    selection: widget.historySelection,
                  ),
                ],
                if (widget.onExit != null) ...[
                  const SizedBox(height: 18),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: widget.exiting ? null : widget.onExit,
                      icon: const Icon(Icons.exit_to_app, size: 18),
                      label: Text(widget.exiting ? '正在退出' : '退出程序'),
                    ),
                  ),
                  if (widget.desktopWarning != null)
                    Text(widget.desktopWarning!),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
