import 'package:material_ui/material_ui.dart';

import '../core/sharing/shared_files_repository.dart';
import '../core/sharing/shared_sources_service.dart';
import '../core/models/terminal_identity.dart';
import '../core/models/peer.dart';
import '../core/terminal/terminal_identity_repository.dart';
import '../core/subscriptions/subscriptions_repository.dart';
import '../core/transfer/transfer_history_repository.dart';
import '../features/settings/settings_page.dart';
import '../features/workspace/workspace_page.dart';
import '../features/workspace/downloads_view_model.dart';
import 'app_theme.dart';
import 'transfer_notifications.dart';

enum AppNetworkStatus {
  localMode,
  interfaceRequired,
  selectedInterfaceUnavailable,
  addressRequired,
  selectedAddressUnavailable,
  preparationFailed,
  listening,
  published,
  publishFailed,
  discoveryFailed,
  listenFailed,
  retrying,
  retryFailed,
  stopped;

  String get label => switch (this) {
    localMode => '本机模式',
    interfaceRequired => '待选择网卡',
    selectedInterfaceUnavailable => '所选网卡不可用',
    addressRequired => '待选择地址',
    selectedAddressUnavailable => '所选地址不可用',
    preparationFailed => '网络准备失败',
    listening => '服务已启动',
    published => '服务已发布',
    publishFailed => '服务发布失败',
    discoveryFailed => '设备发现失败',
    listenFailed => '监听失败',
    retrying => '正在重试网络',
    retryFailed => '网络重试失败',
    stopped => '服务未启动',
  };
}

/// 网卡菜单的展示数据，系统标识用于回传选择，地址文本只用于展示。
class AppNetworkOption {
  const AppNetworkOption({
    required this.adapterName,
    required this.name,
    required this.addresses,
  });

  final String adapterName;
  final String name;
  final String addresses;
}

/// 地址值使用规范化的数字形式，展示文本可带当前网卡作用域。
class AppNetworkAddressOption {
  const AppNetworkAddressOption({required this.address, required this.label});
  final String address;
  final String label;
}

/// 菜单项携带所属网卡，避免菜单打开后候选变化导致选择错配。
class AppNetworkChoice {
  const AppNetworkChoice({required this.adapterName, this.address});
  final String adapterName;
  final String? address;
}

/// 保留各页面状态，向工作区传递终端身份和运行时核验结果。
class AppShell extends StatefulWidget {
  const AppShell({
    required this.sharedFilesRepository,
    required this.terminalRepository,
    this.subscriptionsRepository,
    this.sharedSources,
    this.downloads,
    this.history,
    this.onExit,
    this.exiting = false,
    this.desktopWarning,
    this.notifications,
    this.networkStatus = AppNetworkStatus.localMode,
    this.verifiedPeers = const [],
    this.onRetryNetwork,
    this.networkOptions = const [],
    this.selectedNetworkAdapterName,
    this.onSelectNetwork,
    this.addressOptions = const [],
    this.addressAdapterName,
    this.selectedAddress,
    this.onSelectAddress,
    super.key,
  });

  final SharedFilesRepository sharedFilesRepository;
  final SharedSourcesService? sharedSources;
  final DownloadsViewModel? downloads;
  final TransferHistoryRepository? history;
  final Future<void> Function()? onExit;
  final bool exiting;
  final String? desktopWarning;
  final TransferNotifications? notifications;
  final TerminalIdentityRepository terminalRepository;
  final SubscriptionsRepository? subscriptionsRepository;
  final AppNetworkStatus networkStatus;
  final List<Peer> verifiedPeers;
  final Future<void> Function()? onRetryNetwork;
  final List<AppNetworkOption> networkOptions;
  final String? selectedNetworkAdapterName;
  final Future<void> Function(String)? onSelectNetwork;
  final List<AppNetworkAddressOption> addressOptions;
  final String? addressAdapterName;
  final String? selectedAddress;
  final Future<void> Function(String, String)? onSelectAddress;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final _workspaceKey = GlobalKey();
  final _settingsKey = GlobalKey();
  int _selectedIndex = 0;
  int _handledNotice = 0;
  String? _historyRecord;
  void _noticeChanged() {
    if (!mounted) return;
    setState(_consumeNotice);
  }

  void _consumeNotice() {
    final notices = widget.notifications;
    if (notices != null && notices.selection != _handledNotice) {
      _handledNotice = notices.selection;
      _historyRecord = notices.selectedRecordId;
      _selectedIndex = 1;
    }
  }

  @override
  void initState() {
    super.initState();
    widget.notifications?.addListener(_noticeChanged);
    _consumeNotice();
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.notifications != widget.notifications) {
      oldWidget.notifications?.removeListener(_noticeChanged);
      widget.notifications?.addListener(_noticeChanged);
      _handledNotice = 0;
      _consumeNotice();
    }
  }

  @override
  void dispose() {
    widget.notifications?.removeListener(_noticeChanged);
    super.dispose();
  }

  void _selectPage(int index) => setState(() => _selectedIndex = index);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<TerminalIdentity>(
      stream: widget.terminalRepository.changes,
      initialData: widget.terminalRepository.identity,
      builder: (context, snapshot) =>
          _buildShell(context, snapshot.requireData),
    );
  }

  Widget _buildShell(BuildContext context, TerminalIdentity identity) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final desktop = constraints.maxWidth > 620;
        final pages = IndexedStack(
          index: _selectedIndex,
          children: [
            WorkspacePage(
              key: _workspaceKey,
              sharedFilesRepository: widget.sharedFilesRepository,
              sharedSources: widget.sharedSources,
              downloads: widget.downloads,
              subscriptionsRepository: widget.subscriptionsRepository,
              terminalName: identity.name,
              localTerminalId: identity.terminalId,
              verifiedPeers: widget.verifiedPeers,
              isActive: _selectedIndex == 0,
            ),
            SettingsPage(
              notifications: widget.notifications,
              historyRecordId: _historyRecord,
              historySelection: _handledNotice,
              onExit: widget.onExit,
              exiting: widget.exiting,
              desktopWarning: widget.desktopWarning,
              history: widget.history,
              key: _settingsKey,
              terminalRepository: widget.terminalRepository,
            ),
          ],
        );

        return Scaffold(
          backgroundColor: desktop ? AppColors.chrome : Colors.white,
          body: SafeArea(
            child: desktop
                ? Column(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            SizedBox(
                              width: constraints.maxWidth > 960 ? 180 : 152,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  10,
                                  22,
                                  10,
                                  14,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    const Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        12,
                                        0,
                                        12,
                                        12,
                                      ),
                                      child: Text(
                                        '工作区',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: AppColors.muted,
                                        ),
                                      ),
                                    ),
                                    _navigation(
                                      0,
                                      Icons.folder_outlined,
                                      '文件共享',
                                    ),
                                    const SizedBox(height: 4),
                                    _navigation(
                                      1,
                                      Icons.settings_outlined,
                                      '设置',
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Expanded(
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  border: Border.all(color: AppColors.border),
                                  borderRadius: const BorderRadius.only(
                                    topLeft: Radius.circular(8),
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: pages,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        height: 27,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: const BoxDecoration(
                          border: Border(
                            top: BorderSide(color: AppColors.border),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.computer_outlined,
                              size: 12,
                              color: AppColors.muted,
                            ),
                            const SizedBox(width: 6),
                            Expanded(child: _networkStatusText(10)),
                            if (widget.networkOptions.isNotEmpty &&
                                widget.onSelectNetwork != null)
                              _networkSelector(24),
                            if (widget.onRetryNetwork != null)
                              _networkRetryButton(24),
                            const SizedBox(width: 12),
                            const Text(
                              'NetPouch',
                              style: TextStyle(
                                fontSize: 10,
                                color: AppColors.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  )
                : Column(
                    children: [
                      Container(
                        height: 54,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: const BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: AppColors.border),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.swap_horiz, size: 24),
                            const SizedBox(width: 8),
                            const Expanded(
                              flex: 2,
                              child: Text(
                                'NetPouch',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: _networkStatusText(11),
                              ),
                            ),
                            if (widget.networkOptions.isNotEmpty &&
                                widget.onSelectNetwork != null)
                              _networkSelector(40),
                            if (widget.onRetryNetwork != null)
                              _networkRetryButton(40),
                          ],
                        ),
                      ),
                      Expanded(child: pages),
                    ],
                  ),
          ),
          bottomNavigationBar: desktop
              ? null
              : SafeArea(
                  top: false,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: AppColors.border)),
                    ),
                    child: Row(
                      children: [
                        Expanded(child: _navigation(0, null, '文件共享')),
                        const SizedBox(width: 6),
                        Expanded(child: _navigation(1, null, '设置')),
                      ],
                    ),
                  ),
                ),
        );
      },
    );
  }

  Widget _networkStatusText(double fontSize) => Tooltip(
    message: widget.networkStatus.label,
    child: Text(
      widget.networkStatus.label,
      key: const ValueKey('app-network-status'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: fontSize, color: AppColors.muted),
    ),
  );

  Widget _networkSelector(double size) => SizedBox(
    width: size,
    height: size,
    child: PopupMenuButton<AppNetworkChoice>(
      key: const ValueKey('select-network'),
      tooltip: '选择共享网络',
      enabled: widget.networkStatus != AppNetworkStatus.retrying,
      padding: EdgeInsets.zero,
      onSelected: (value) {
        if (value.address != null) {
          widget.onSelectAddress?.call(value.adapterName, value.address!);
        } else {
          widget.onSelectNetwork?.call(value.adapterName);
        }
      },
      itemBuilder: (context) => [
        for (final option in widget.networkOptions)
          PopupMenuItem<AppNetworkChoice>(
            value: AppNetworkChoice(adapterName: option.adapterName),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        option.name.isEmpty ? '未命名网卡' : option.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        option.addresses,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (option.adapterName == widget.selectedNetworkAdapterName)
                  const Icon(Icons.check, size: 16, color: AppColors.text)
                else
                  const SizedBox(width: 16),
              ],
            ),
          ),
        if (widget.addressOptions.isNotEmpty &&
            widget.addressAdapterName != null &&
            widget.onSelectAddress != null) ...[
          const PopupMenuDivider(),
          const PopupMenuItem<AppNetworkChoice>(
            enabled: false,
            height: 28,
            child: Text(
              '监听地址',
              style: TextStyle(fontSize: 11, color: AppColors.muted),
            ),
          ),
          for (final option in widget.addressOptions)
            PopupMenuItem<AppNetworkChoice>(
              value: AppNetworkChoice(
                adapterName: widget.addressAdapterName!,
                address: option.address,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      option.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (option.address == widget.selectedAddress)
                    const Icon(Icons.check, size: 16, color: AppColors.text)
                  else
                    const SizedBox(width: 16),
                ],
              ),
            ),
        ],
      ],
      child: Center(
        child: Icon(
          Icons.settings_ethernet,
          size: size == 24 ? 14 : 18,
          color: AppColors.muted,
        ),
      ),
    ),
  );

  Widget _networkRetryButton(double size) => IconButton(
    key: const ValueKey('retry-network'),
    tooltip: '重试网络',
    padding: EdgeInsets.zero,
    constraints: BoxConstraints.tightFor(width: size, height: size),
    iconSize: size == 24 ? 14 : 18,
    color: AppColors.muted,
    onPressed: widget.networkStatus == AppNetworkStatus.retrying
        ? null
        : widget.onRetryNetwork,
    icon: const Icon(Icons.refresh),
  );

  Widget _navigation(int index, IconData? icon, String label) {
    final selected = index == _selectedIndex;
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? AppColors.selected : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          hoverColor: AppColors.hover,
          onTap: () => _selectPage(index),
          child: SizedBox(
            height: icon == null ? 42 : 38,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (selected && icon != null)
                  Positioned(
                    left: 0,
                    top: 11,
                    bottom: 11,
                    child: Container(width: 3, color: AppColors.text),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 13),
                  child: Row(
                    mainAxisAlignment: icon == null
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.start,
                    children: [
                      if (icon != null) ...[
                        Icon(icon, size: 17, color: AppColors.muted),
                        const SizedBox(width: 11),
                      ],
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          color: selected ? AppColors.text : AppColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
