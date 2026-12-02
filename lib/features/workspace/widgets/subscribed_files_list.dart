import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';
import '../../../core/models/file_subscription.dart';
import '../../../core/models/peer.dart';
import '../subscriptions_view_model.dart';
import '../subscription_sources_view_model.dart';
import 'shared_file_tile.dart';
import '../downloads_view_model.dart';
import 'subscription_update_dialog.dart';

/// 订阅列表与发现结果分开保存，只用当前已核验记录补充来源显示信息。
/// 来源缺席不等于取消订阅，登记版本也不表示已经保存了本地文件。
class SubscribedFilesList extends StatelessWidget {
  const SubscribedFilesList({
    required this.model,
    required this.peers,
    required this.compact,
    required this.sources,
    required this.downloads,
    super.key,
  });
  final SubscriptionsViewModel model;
  final List<Peer> peers;
  final bool compact;
  final SubscriptionSourcesViewModel sources;
  final DownloadsViewModel downloads;

  Future<void> _showUpdate(
    BuildContext context,
    FileSubscription subscription,
  ) async {
    if (sources.latestUpdate(subscription) == null &&
        !downloads.hasPendingUpdate(subscription)) {
      return;
    }
    // 每次打开重新确认来源及本地内容；读取不阻塞弹窗，也不触发下载或改写订阅。
    unawaited(sources.refresh());
    unawaited(downloads.checkLocalCopy(subscription));
    await showDialog<void>(
      context: context,
      builder: (_) => SubscriptionUpdateDialog(
        subscription: subscription,
        sources: sources,
        downloads: downloads,
        peer: peers
            .where((p) => p.terminalId == subscription.sourceTerminalId)
            .firstOrNull,
      ),
    );
  }

  Future<void> _download(
    BuildContext context,
    FileSubscription subscription,
    Peer peer,
  ) async {
    await downloads.download(subscription, peer);
    final result = downloads.state(subscription);
    if (context.mounted &&
        (result?.phase == DownloadPhase.failed ||
            result?.phase == DownloadPhase.awaitingSave ||
            result?.phase == DownloadPhase.paused ||
            result?.phase == DownloadPhase.completed) &&
        result?.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(result!.error!)));
    }
  }

  Future<void> _save(
    BuildContext context,
    FileSubscription subscription, {
    bool chooseLocation = false,
  }) async {
    await downloads.save(subscription, chooseLocation: chooseLocation);
    final error = downloads.state(subscription)?.error;
    if (context.mounted && error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
  }

  Future<void> _remove(
    BuildContext context,
    FileSubscription subscription,
  ) async {
    await model.unsubscribe(subscription);
    if (context.mounted && model.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(model.error!)));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([model, sources, downloads]),
    builder: (context, _) {
      if (model.subscriptions.isEmpty) {
        return const Center(child: Text('暂无订阅文件'));
      }
      final sourcePeers = {for (final peer in peers) peer.terminalId: peer};
      return ListView.separated(
        itemCount: model.subscriptions.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final subscription = model.subscriptions[index];
          final source = sourcePeers[subscription.sourceTerminalId];
          final statusLabel = sources.isUpdateDeferred(subscription)
              ? '已暂缓更新'
              : sources.status(subscription).label;
          final pendingUpdate = downloads.hasPendingUpdate(subscription);
          final hasUpdate =
              sources.latestUpdate(subscription) != null || pendingUpdate;
          final download = downloads.state(subscription);
          final ready = downloads.readyToSave(subscription);
          final copyStatus = downloads.localCopyStatus(subscription);
          final info = Row(
            children: [
              const Icon(Icons.insert_drive_file_outlined, size: 26),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Tooltip(
                      message:
                          '${subscription.file.name}\n登记版本：${subscription.file.version}',
                      child: Text(
                        subscription.file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Tooltip(
                      message: subscription.sourceTerminalId,
                      child: Text(
                        '${source?.name ?? subscription.sourceName} · ${subscription.file.sizeBytes} B',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final status = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (downloads.updateState(subscription) case final update?)
                Text(
                  '新版 · ${update.label}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: AppColors.muted),
                ),
              Tooltip(
                message: download?.error ?? download?.path ?? '未下载',
                child: Text(
                  download?.label ?? '未下载',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: AppColors.muted),
                ),
              ),
              if (statusLabel != null)
                Text(
                  statusLabel,
                  style: TextStyle(fontSize: 11, color: AppColors.muted),
                ),
              if (copyStatus != null) ...[
                Text(
                  copyStatus.label,
                  style: const TextStyle(fontSize: 11, color: AppColors.muted),
                ),
                IconButton(
                  tooltip: '检查本地文件',
                  icon: const Icon(Icons.fact_check_outlined, size: 18),
                  onPressed: downloads.canCheckLocalCopy(subscription)
                      ? () => downloads.checkLocalCopy(subscription)
                      : null,
                ),
              ],
            ],
          );
          final remove = TextButton(
            key: ValueKey(
              'unsubscribe-${subscription.sourceTerminalId}-${subscription.file.shareId}',
            ),
            onPressed:
                model.saving ||
                    pendingUpdate ||
                    (download?.active ?? false) ||
                    downloads.canResume(subscription)
                ? null
                : () => _remove(context, subscription),
            child: const Text('取消订阅'),
          );
          final updateAction = TextButton(
            key: ValueKey(
              'update-${subscription.sourceTerminalId}-${subscription.file.shareId}',
            ),
            onPressed: (download?.active ?? false) || model.saving
                ? null
                : () => _showUpdate(context, subscription),
            child: const Text('查看更新'),
          );
          final downloadAction = TextButton(
            key: ValueKey(
              'download-${subscription.sourceTerminalId}-${subscription.file.shareId}',
            ),
            onPressed: pendingUpdate
                ? null
                : download?.phase == DownloadPhase.downloading ||
                      download?.phase == DownloadPhase.retrying ||
                      download?.phase == DownloadPhase.queued
                ? () => downloads.pause(subscription)
                : ready
                ? (download?.active ?? false)
                      ? null
                      : () => _save(context, subscription)
                : (download?.active ?? false) ||
                      download?.phase == DownloadPhase.completed ||
                      source == null ||
                      sources.status(subscription) !=
                          SubscriptionSourceStatus.shared
                ? null
                : () => _download(context, subscription, source),
            child: Text(
              download?.phase == DownloadPhase.downloading ||
                      download?.phase == DownloadPhase.retrying ||
                      download?.phase == DownloadPhase.queued
                  ? '暂停'
                  : download?.phase == DownloadPhase.choosing
                  ? '选择中'
                  : download?.phase == DownloadPhase.saving
                  ? '保存中'
                  : ready
                  ? download?.error == null
                        ? '保存'
                        : '重试保存'
                  : downloads.canResume(subscription)
                  ? '继续'
                  : download?.phase == DownloadPhase.paused
                  ? '继续'
                  : '下载',
            ),
          );
          final saveAs = IconButton(
            key: ValueKey(
              'save-as-${subscription.sourceTerminalId}-${subscription.file.shareId}',
            ),
            tooltip: '另存为',
            icon: const Icon(Icons.save_as_outlined, size: 16),
            onPressed: (download?.active ?? false)
                ? null
                : () => _save(context, subscription, chooseLocation: true),
          );
          final cancelDownload = IconButton(
            key: ValueKey(
              'cancel-download-${subscription.sourceTerminalId}-${subscription.file.shareId}',
            ),
            tooltip: '取消下载',
            icon: const Icon(Icons.close, size: 16),
            onPressed: () async {
              await downloads.cancel(subscription);
              if (context.mounted &&
                  downloads.state(subscription)?.error != null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(downloads.state(subscription)!.error!),
                  ),
                );
              }
            },
          );
          return Padding(
            key: ValueKey(subscription.key),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 16,
              vertical: 10,
            ),
            child: compact
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      info,
                      const SizedBox(height: 6),
                      if (ready || hasUpdate) ...[
                        status,
                        Wrap(
                          alignment: WrapAlignment.end,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            downloadAction,
                            if (hasUpdate) updateAction,
                            if (ready) saveAs,
                            if (downloads.canResume(subscription) ||
                                (download?.active ?? false))
                              cancelDownload,
                            remove,
                          ],
                        ),
                      ] else
                        Row(
                          children: [
                            Expanded(child: status),
                            downloadAction,
                            if (downloads.canResume(subscription) ||
                                (download?.active ?? false))
                              cancelDownload,
                            remove,
                          ],
                        ),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: info),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: SharedFileTile.statusWidth,
                        child: status,
                      ),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: SharedFileTile.actionsWidth,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              downloadAction,
                              if (hasUpdate) updateAction,
                              if (ready) saveAs,
                              if (downloads.canResume(subscription) ||
                                  (download?.active ?? false))
                                cancelDownload,
                              remove,
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
          );
        },
      );
    },
  );
}
