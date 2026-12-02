import 'package:material_ui/material_ui.dart';

import '../../../core/models/file_subscription.dart';
import '../../../core/models/peer.dart';
import '../../../core/protocol/shared_catalog.dart';
import '../../../core/models/file_replacement.dart';
import '../downloads_view_model.dart';
import '../subscription_sources_view_model.dart';

/// 查看只触发读取；新版另存必须明确点击，旧订阅保留到文件校验与提交成功。
class SubscriptionUpdateDialog extends StatelessWidget {
  const SubscriptionUpdateDialog({
    required this.subscription,
    required this.sources,
    required this.downloads,
    this.peer,
    super.key,
  });
  final FileSubscription subscription;
  final SubscriptionSourcesViewModel sources;
  final DownloadsViewModel downloads;
  final Peer? peer;

  Future<void> _saveUpdate(
    BuildContext context,
    SharedFileMetadata? latest, {
    bool chooseLocation = false,
    bool overwrite = false,
  }) async {
    final accepted = await downloads.saveUpdateAs(
      subscription,
      latest: latest,
      peer: peer,
      chooseLocation: chooseLocation,
      overwrite: overwrite,
      confirmOverwrite: (approval, modified) =>
          _confirmOverwrite(context, approval, modified),
      isCurrent: () => identical(sources.latestUpdate(subscription), latest),
    );
    if (accepted && context.mounted) {
      final backup = downloads.replacementBackupPath(subscription);
      if (backup != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('更新完成，旧文件备份：$backup')));
      }
      Navigator.of(context).pop();
    }
  }

  Future<bool> _confirmOverwrite(
    BuildContext context,
    ReplacementApproval approval,
    bool modified,
  ) async {
    if (!context.mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(modified ? '覆盖本地修改？' : '覆盖原文件？'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(approval.path),
                  const SizedBox(height: 12),
                  Text(
                    modified
                        ? '此文件已在本地修改。确认后使用新版替换，旧内容会保留备份。'
                        : '确认后使用新版替换，旧文件会保留备份。',
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('确认覆盖'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _cancelUpdate(BuildContext context) async {
    final plan = downloads.updateTask(subscription)?.replacement;
    if (plan != null && plan.started) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('取消覆盖更新？'),
          content: SingleChildScrollView(
            child: Text('取消不会还原已经完成的覆盖。已保存文件及已有备份会保留。\n备份位置：${plan.backup}'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('返回'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('保留文件并取消'),
            ),
          ],
        ),
      );
      if (accepted != true || !context.mounted) return;
    }
    await downloads.cancelUpdate(subscription);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([sources, downloads]),
    builder: (context, _) {
      final latest = sources.latestUpdate(subscription);
      final copyStatus = downloads.localCopyStatus(subscription);
      final path = downloads.localCopyPath(subscription);
      final task = downloads.updateTask(subscription);
      final update = downloads.updateState(subscription);
      final active = update?.active ?? false;
      return AlertDialog(
        title: const Text('来源更新'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('已订阅：${subscription.file.name}'),
              Text('${subscription.file.sizeBytes} B'),
              const SizedBox(height: 12),
              if (latest != null) ...[
                Text('来源新版：${latest.name}'),
                Text('${latest.sizeBytes} B'),
              ] else
                Text(sources.status(subscription).label ?? '来源当前没有新版'),
              if (task != null) ...[
                const SizedBox(height: 12),
                Text(
                  '${task.replacement == null ? '正在另存' : '覆盖更新'}：${task.file.name}',
                ),
                Text('${task.file.sizeBytes} B'),
                if (task.replacement case final plan?) ...[
                  Text('覆盖目标：${plan.target}'),
                  if (plan.started) Text('备份位置：${plan.backup}'),
                ],
              ],
              if (update != null) ...[
                const SizedBox(height: 12),
                Text('新版 · ${update.label}'),
                if (update.path != null)
                  Text(
                    update.path!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (update.error != null) Text(update.error!),
              ],
              const SizedBox(height: 12),
              Text(copyStatus?.label ?? '尚无本地校验基线'),
              if (path != null)
                Tooltip(
                  message: path,
                  child: Text(
                    path,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (copyStatus != null)
                TextButton(
                  onPressed: downloads.canCheckLocalCopy(subscription)
                      ? () => downloads.checkLocalCopy(subscription)
                      : null,
                  child: const Text('检查本地文件'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
          TextButton(
            onPressed:
                latest == null || downloads.hasPendingUpdate(subscription)
                ? null
                : () {
                    if (sources.deferUpdate(subscription, latest)) {
                      Navigator.of(context).pop();
                    }
                  },
            child: const Text('暂不处理'),
          ),
          if (downloads.supportsSubscriptionUpdates) ...[
            if (active)
              TextButton(
                onPressed: () => downloads.pauseUpdate(subscription),
                child: const Text('暂停新版'),
              )
            else
              TextButton(
                onPressed:
                    (task == null &&
                        (latest == null ||
                            latest.contentSha256 == null ||
                            peer == null))
                    ? null
                    : () => _saveUpdate(context, latest),
                child: Text(
                  task == null
                      ? '另存新版'
                      : task.replacement != null
                      ? '继续覆盖'
                      : update?.phase == DownloadPhase.completed
                      ? '重试登记'
                      : update?.phase == DownloadPhase.awaitingSave
                      ? '保存新版'
                      : '继续新版',
                ),
              ),
            if (!active && task == null && path != null)
              TextButton(
                onPressed:
                    latest == null ||
                        latest.contentSha256 == null ||
                        peer == null
                    ? null
                    : () => _saveUpdate(context, latest, overwrite: true),
                child: const Text('覆盖原位置'),
              ),
            if (!active &&
                task?.replacement == null &&
                update?.phase == DownloadPhase.awaitingSave)
              TextButton(
                onPressed: () =>
                    _saveUpdate(context, latest, chooseLocation: true),
                child: const Text('另选位置'),
              ),
            if (downloads.hasPendingUpdate(subscription))
              TextButton(
                onPressed: () => _cancelUpdate(context),
                child: const Text('取消新版'),
              ),
          ],
        ],
      );
    },
  );
}
