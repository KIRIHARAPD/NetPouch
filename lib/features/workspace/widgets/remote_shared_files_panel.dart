import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';
import '../../../core/models/peer.dart';
import '../remote_files_view_model.dart';
import '../subscriptions_view_model.dart';
import '../../../core/protocol/shared_catalog.dart';

/// 远端清单只展示公开元数据，订阅只保存关系，此阶段不触发下载。
class RemoteSharedFilesPanel extends StatelessWidget {
  const RemoteSharedFilesPanel({
    required this.peer,
    required this.model,
    this.subscriptions,
    super.key,
  });
  final Peer peer;
  final RemoteFilesViewModel model;
  final SubscriptionsViewModel? subscriptions;

  Future<void> _subscribe(BuildContext context, SharedFileMetadata file) async {
    final state = subscriptions;
    if (state == null) return;
    await state.subscribe(peer, file);
    if (context.mounted && state.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(state.error!)));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([model, ?subscriptions]),
    builder: (context, _) => Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${peer.name}的共享',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                onPressed: model.loading ? null : model.refresh,
                tooltip: '刷新共享清单',
                icon: const Icon(Icons.refresh, size: 20),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: model.loading
              ? const Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : model.error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(model.error!, textAlign: TextAlign.center),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: model.refresh,
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                )
              : (model.catalog?.files.isEmpty ?? true)
              ? const Center(child: Text('对方暂无共享文件'))
              : ListView.separated(
                  itemCount: model.catalog!.files.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final file = model.catalog!.files[index];
                    return ListTile(
                      key: ValueKey(file.shareId),
                      leading: const Icon(
                        Icons.insert_drive_file_outlined,
                        size: 24,
                      ),
                      title: Text(
                        file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        file.available ? '${file.sizeBytes} B' : '源文件不可用',
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.muted,
                        ),
                      ),
                      trailing: subscriptions == null
                          ? null
                          : TextButton(
                              key: ValueKey(
                                'subscribe-${peer.terminalId}-${file.shareId}',
                              ),
                              onPressed:
                                  !file.available ||
                                      subscriptions!.saving ||
                                      subscriptions!.contains(
                                        peer.terminalId,
                                        file.shareId,
                                      )
                                  ? null
                                  : () => _subscribe(context, file),
                              child: Text(
                                subscriptions!.contains(
                                      peer.terminalId,
                                      file.shareId,
                                    )
                                    ? '已订阅'
                                    : '订阅',
                              ),
                            ),
                    );
                  },
                ),
        ),
      ],
    ),
  );
}
