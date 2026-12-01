import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_theme.dart';
import '../../core/models/shared_file.dart';
import '../../core/models/peer.dart';
import '../../core/sharing/shared_files_repository.dart';
import '../../core/sharing/shared_sources_service.dart';
import '../../core/subscriptions/subscriptions_repository.dart';
import '../../platform/file_selection_service.dart';
import 'widgets/shared_file_tile.dart';
import 'widgets/desktop_file_drop_area.dart';
import 'widgets/terminal_selector.dart';
import 'workspace_view_model.dart';
import 'terminal_selection_view_model.dart';
import 'remote_files_view_model.dart';
import 'widgets/remote_shared_files_panel.dart';
import 'subscriptions_view_model.dart';
import 'widgets/subscribed_files_list.dart';
import 'subscription_sources_view_model.dart';
import 'downloads_view_model.dart';

/// 本机共享操作和终端浏览的页面组合；网络发现由应用运行时负责。
class WorkspacePage extends StatefulWidget {
  const WorkspacePage({
    required this.sharedFilesRepository,
    required this.terminalName,
    this.localTerminalId,
    this.verifiedPeers = const [],
    this.isActive = true,
    this.fileSelectionService,
    this.fetchSharedCatalog,
    this.subscriptionsRepository,
    this.sharedSources,
    this.downloads,
    super.key,
  });

  final SharedFilesRepository sharedFilesRepository;
  final SharedSourcesService? sharedSources;
  final DownloadsViewModel? downloads;
  final String terminalName;
  final String? localTerminalId;
  final List<Peer> verifiedPeers;
  final bool isActive;
  final FileSelectionService? fileSelectionService;
  final SharedCatalogFetcher? fetchSharedCatalog;
  final SubscriptionsRepository? subscriptionsRepository;

  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage> {
  late final _downloads = widget.downloads ?? DownloadsViewModel();
  late final _ownsDownloads = widget.downloads == null;
  // 正式应用由会话持有仓库，独立预览及界面测试允许使用临时内存仓库。
  late final _subscriptionsRepository =
      widget.subscriptionsRepository ?? SubscriptionsRepository();
  late final _ownsSubscriptions = widget.subscriptionsRepository == null;
  late final _subscriptions = SubscriptionsViewModel(
    repository: _subscriptionsRepository,
  );
  late final _subscriptionSources = SubscriptionSourcesViewModel(
    fetchCatalog: widget.fetchSharedCatalog,
  );
  late final _remoteFiles = RemoteFilesViewModel(
    fetchCatalog: widget.fetchSharedCatalog,
  );
  late final _terminalSelection = TerminalSelectionViewModel(
    localName: widget.terminalName,
    localTerminalId: widget.localTerminalId,
    verifiedPeers: widget.verifiedPeers,
  );
  late final _viewModel = WorkspaceViewModel(
    sharedSources: widget.sharedSources,
    sharedFilesRepository: widget.sharedFilesRepository,
    fileSelectionService: widget.fileSelectionService ?? FileSelectionService(),
  );

  @override
  void initState() {
    super.initState();
    _terminalSelection.addListener(_onTerminalChanged);
    _subscriptions.addListener(_updateSubscriptionSources);
    _updateSubscriptionSources();
  }

  void _updateSubscriptionSources() {
    _subscriptionSources.update(
      peers: widget.verifiedPeers,
      subscriptions: _subscriptions.subscriptions,
    );
  }

  void _onTerminalChanged() {
    unawaited(_remoteFiles.show(_terminalSelection.selectedPeer));
  }

  @override
  void didUpdateWidget(covariant WorkspacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _viewModel.setSharedSources(widget.sharedSources);
    _terminalSelection.update(
      localName: widget.terminalName,
      localTerminalId: widget.localTerminalId,
      verifiedPeers: widget.verifiedPeers,
    );
    _updateSubscriptionSources();
  }

  Future<void> _shareFiles() async {
    await _viewModel.shareFiles();
    _showError();
  }

  Future<void> _shareDroppedFiles(List<String> paths) async {
    _terminalSelection.select(null);
    await _viewModel.shareDroppedFiles(paths);
    _showError();
  }

  void _showError() {
    if (!mounted) return;
    final error = _viewModel.errorMessage;
    if (error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
  }

  Widget _dropArea(Widget child) {
    final desktop =
        !kIsWeb &&
        switch (defaultTargetPlatform) {
          TargetPlatform.windows ||
          TargetPlatform.macOS ||
          TargetPlatform.linux => true,
          _ => false,
        };
    if (!desktop) return child;
    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) => DesktopFileDropArea(
        enabled:
            widget.isActive &&
            !_viewModel.isSelecting &&
            (ModalRoute.of(context)?.isCurrent ?? true),
        // 文件始终加入本机共享，拖入远端页面也先切回本机。
        onEntered: () {
          _terminalSelection.select(null);
          _viewModel.selectSection(FileSection.shared);
        },
        onFilesDropped: _shareDroppedFiles,
        onRejected: (message) =>
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(message))),
        child: child,
      ),
    );
  }

  Future<void> _confirmStopSharing(SharedFile file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('停止共享？'),
        content: Text(file.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('停止共享'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _viewModel.stopSharing(file);
      if (!mounted) return;
      final error = _viewModel.errorMessage;
      if (error != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error)));
      }
    }
  }

  @override
  void dispose() {
    if (_ownsDownloads) unawaited(_downloads.close());
    _subscriptions.removeListener(_updateSubscriptionSources);
    _subscriptionSources.dispose();
    _subscriptions.dispose();
    if (_ownsSubscriptions) {
      unawaited(_subscriptionsRepository.close());
    }
    _terminalSelection.removeListener(_onTerminalChanged);
    _remoteFiles.dispose();
    _terminalSelection.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = MediaQuery.sizeOf(context).width <= 620;
        final compactFiles = constraints.maxWidth < 600;

        return Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? 12 : (constraints.maxWidth < 700 ? 14 : 24),
            compact ? 16 : 20,
            compact ? 12 : (constraints.maxWidth < 700 ? 14 : 24),
            compact ? 12 : 16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TerminalSelector(compact: compact, selection: _terminalSelection),
              SizedBox(height: compact ? 12 : 16),
              Expanded(
                child: _dropArea(
                  Container(
                    clipBehavior: Clip.antiAlias,
                    foregroundDecoration: BoxDecoration(
                      border: Border.all(color: AppColors.border),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border.all(color: AppColors.border),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: ListenableBuilder(
                      listenable: _terminalSelection,
                      builder: (context, _) => !_terminalSelection.isLocal
                          ? RemoteSharedFilesPanel(
                              peer: _terminalSelection.selectedPeer!,
                              model: _remoteFiles,
                              subscriptions: _subscriptions,
                            )
                          : ListenableBuilder(
                              listenable: _viewModel,
                              builder: (context, child) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: compact ? 12 : 16,
                                        vertical: 12,
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              '我的文件',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleLarge,
                                            ),
                                          ),
                                          if (_viewModel.section ==
                                              FileSection.subscribed)
                                            IconButton(
                                              onPressed:
                                                  _subscriptionSources.refresh,
                                              tooltip: '刷新订阅来源',
                                              icon: const Icon(
                                                Icons.refresh,
                                                size: 20,
                                              ),
                                            )
                                          else ...[
                                            if (_viewModel.canCheckSources)
                                              IconButton(
                                                onPressed:
                                                    _viewModel.refreshSources,
                                                tooltip: '检查共享文件',
                                                icon: const Icon(
                                                  Icons.refresh,
                                                  size: 20,
                                                ),
                                              ),
                                            FilledButton.icon(
                                              onPressed: _viewModel.isSelecting
                                                  ? null
                                                  : _shareFiles,
                                              style: FilledButton.styleFrom(
                                                minimumSize: Size(
                                                  0,
                                                  compact ? 36 : 32,
                                                ),
                                              ),
                                              icon: const Icon(
                                                Icons.add,
                                                size: 15,
                                              ),
                                              label: const Text('共享文件'),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: compact ? 12 : 16,
                                      ),
                                      child: Row(
                                        children: [
                                          for (final section
                                              in FileSection.values)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: 16,
                                              ),
                                              child: _SectionTab(
                                                label: section.label,
                                                selected:
                                                    _viewModel.section ==
                                                    section,
                                                onPressed: () => _viewModel
                                                    .selectSection(section),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    const Divider(
                                      height: 1,
                                      color: Color(0xFFE0E0E0),
                                    ),
                                    if (!compactFiles)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 8,
                                        ),
                                        decoration: const BoxDecoration(
                                          color: AppColors.chrome,
                                          border: Border(
                                            bottom: BorderSide(
                                              color: AppColors.border,
                                            ),
                                          ),
                                        ),
                                        child: const DefaultTextStyle(
                                          style: TextStyle(
                                            fontFamily: 'Microsoft YaHei',
                                            fontSize: 11,
                                            color: AppColors.muted,
                                          ),
                                          child: Row(
                                            children: [
                                              Expanded(child: Text('文件 / 来源')),
                                              SizedBox(width: 16),
                                              SizedBox(
                                                width:
                                                    SharedFileTile.statusWidth,
                                                child: Text('状态'),
                                              ),
                                              SizedBox(width: 16),
                                              SizedBox(
                                                width:
                                                    SharedFileTile.actionsWidth,
                                                child: Align(
                                                  alignment:
                                                      Alignment.centerRight,
                                                  child: Text('操作'),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    Expanded(
                                      child:
                                          _viewModel.section ==
                                              FileSection.subscribed
                                          ? SubscribedFilesList(
                                              downloads: _downloads,
                                              model: _subscriptions,
                                              sources: _subscriptionSources,
                                              peers: widget.verifiedPeers,
                                              compact: compactFiles,
                                            )
                                          : _viewModel.section ==
                                                    FileSection.shared &&
                                                _viewModel
                                                    .sharedFiles
                                                    .isNotEmpty
                                          ? ListView.separated(
                                              itemCount:
                                                  _viewModel.sharedFiles.length,
                                              separatorBuilder:
                                                  (context, index) =>
                                                      const Divider(
                                                        height: 1,
                                                        color: Color(
                                                          0xFFE0E0E0,
                                                        ),
                                                      ),
                                              itemBuilder: (context, index) {
                                                final file = _viewModel
                                                    .sharedFiles[index];
                                                return SharedFileTile(
                                                  key: ValueKey(
                                                    file.referenceKey,
                                                  ),
                                                  file: file,
                                                  statusLabel: _viewModel
                                                      .sourceStatus(file),
                                                  compact: compactFiles,
                                                  onStopSharing:
                                                      _viewModel.isSelecting
                                                      ? null
                                                      : () =>
                                                            _confirmStopSharing(
                                                              file,
                                                            ),
                                                );
                                              },
                                            )
                                          : Center(
                                              child: Padding(
                                                padding: const EdgeInsets.all(
                                                  16,
                                                ),
                                                child: Text(
                                                  _viewModel.section ==
                                                          FileSection.shared
                                                      ? '暂无共享文件'
                                                      : '暂无订阅文件',
                                                  style: const TextStyle(
                                                    color: Color(0xFF666666),
                                                  ),
                                                ),
                                              ),
                                            ),
                                    ),
                                  ],
                                );
                              },
                            ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SectionTab extends StatelessWidget {
  const _SectionTab({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? const Color(0xFF202020) : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: TextButton(
          onPressed: onPressed,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 32),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: const RoundedRectangleBorder(),
            foregroundColor: selected
                ? const Color(0xFF181818)
                : const Color(0xFF666666),
            padding: const EdgeInsets.symmetric(vertical: 9),
          ),
          child: Text(label),
        ),
      ),
    );
  }
}
