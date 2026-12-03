import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import '../core/sharing/shared_files_repository.dart';
import '../core/discovery/peer_registry.dart';
import '../core/models/peer.dart';
import '../core/ports/peer_discovery.dart';
import '../core/ports/peer_service_publisher.dart';
import '../core/terminal/terminal_identity_repository.dart';
import '../core/subscriptions/subscriptions_repository.dart';
import '../storage/subscriptions_json_store.dart';
import '../storage/download_checkpoints_json_store.dart';
import '../core/transfer/file_download_service.dart';
import '../core/transfer/transfer_history_repository.dart';
import '../storage/transfer_history_json_store.dart';
import '../core/transfer/local_copies_repository.dart';
import '../core/subscriptions/subscription_updates_repository.dart';
import '../storage/subscription_updates_json_store.dart';
import '../storage/local_copies_json_store.dart';
import '../platform/local_download_target.dart';
import '../features/workspace/downloads_view_model.dart';
import '../platform/windows_peer_service_publisher.dart';
import '../platform/windows_peer_discovery.dart';
import '../storage/shared_files_json_store.dart';
import '../storage/terminal_identity_file_store.dart';
import 'app_shell.dart';
import 'app_runtime.dart';
import 'network_preparation.dart';
import '../core/ports/desktop_host.dart';
import '../platform/windows_desktop_host.dart';
import 'desktop_lifecycle.dart';
import '../core/ports/notification_host.dart';
import '../platform/windows_notification_host.dart';
import '../storage/notification_settings_json_store.dart';
import '../features/settings/notification_settings.dart';
import 'transfer_notifications.dart';

/// 一次应用会话持有的资源；重试网络复用身份和清单，只替换运行时。
typedef AppSession = ({
  SharedFilesRepository sharedFiles,
  SubscriptionsRepository subscriptions,
  DownloadsViewModel downloads,
  TransferHistoryRepository history,
  TransferNotifications notifications,
  TerminalIdentityRepository terminal,
  AppRuntime runtime,
  NetworkPreparationResult networkPreparation,
  Object? runtimeStartError,
});

/// 恢复本机数据后准备网络并启动运行时，统一负责重试及退出清理。
/// 依赖工厂允许测试替换系统网络调用，正式启动使用平台实现。
class AppBootstrap extends StatefulWidget {
  const AppBootstrap({
    super.key,
    this.networkPreparation,
    this.openSharedFilesStore,
    this.createPublisher,
    this.createDiscovery,
    this.desktopHost,
    this.notificationHost,
  });

  final NetworkPreparation? networkPreparation;
  final Future<SharedFilesJsonStore> Function()? openSharedFilesStore;
  final PeerServicePublisher? Function(NetworkPreparationResult)?
  createPublisher;
  final PeerDiscovery? Function(NetworkPreparationResult)? createDiscovery;
  final DesktopHost? desktopHost;
  final NotificationHost? notificationHost;

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  late Future<AppSession> _session = _restore();
  AppSession? _activeSession;
  late final AppLifecycleListener _lifecycleListener;
  DesktopLifecycle? _desktop;
  Future<void>? _shutdownTask;
  bool _exiting = false;
  bool _retryingNetwork = false;
  Future<void>? _networkRetry;
  Object? _networkRetryError;
  String? _selectedAdapterName;
  InternetAddress? _selectedAddress;

  @override
  void initState() {
    super.initState();
    final host =
        widget.desktopHost ??
        (Platform.isWindows ? WindowsDesktopHost() : null);
    if (host != null) {
      _desktop = DesktopLifecycle(host, shutdown: _shutdown);
      _desktop!.addListener(_desktopChanged);
    }
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        if (_desktop != null) {
          // Windows 的最终销毁由外壳统一处理，失败时保留可重试窗口。
          await _desktop!.requestExit();
          return AppExitResponse.cancel;
        }
        await _shutdown();
        return AppExitResponse.exit;
      },
    );
  }

  void _desktopChanged() {
    if (mounted) setState(() {});
  }

  /// 启动中退出也等待恢复流程释放身份锁；网络重试与正常退出共用清理路径。
  Future<void> _shutdown() => _shutdownTask ??=
      (() async {
        _exiting = true;
        await _desktop?.host.beginExit();
        try {
          await _session;
        } catch (_) {
          /* 启动失败由恢复流程清理已获得的资源。 */
        }
        final session = _activeSession;
        await session?.notifications.close();
        if (session != null) await _closeSession(session);
      }()).catchError((Object error, StackTrace stack) {
        _shutdownTask = null;
        Error.throwWithStackTrace(error, stack);
      });

  /// 先获取身份锁再读取身份；任何中途失败都释放已获得的资源。
  Future<AppSession> _restore() async {
    try {
      return await _restoreSession();
    } catch (error) {
      // 失败画面也必须可达；成功转交已有窗口时当前窗口保持隐藏并退出。
      if (error is! ExistingInstanceActivated) {
        try {
          await _desktop?.host.showWindow();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<AppSession> _restoreSession() async {
    final store =
        await (widget.openSharedFilesStore ?? SharedFilesJsonStore.open)();
    await store.file.parent.create(recursive: true);
    if (_desktop != null &&
        !await _desktop!.host.claimInstance(store.file.parent.absolute.path)) {
      _exiting = true;
      try {
        await _desktop!.host.completeExit();
      } catch (_) {
        _exiting = false;
        throw const DesktopInstanceException('已激活已有实例，但无法关闭当前窗口，请关闭后重试');
      }
      throw ExistingInstanceActivated();
    }
    final identityStore = await TerminalIdentityFileStore.open(
      store.file.parent,
    );
    TerminalIdentityRepository? terminal;
    SubscriptionsRepository? subscriptions;
    SharedFilesRepository? repository;
    DownloadsViewModel? downloads;
    TransferHistoryRepository? history;
    TransferNotifications? notifications;
    AppRuntime? runtime;
    try {
      await _desktop?.initialize();
      await _desktop?.host.showWindow();
      repository = SharedFilesRepository(store: store);
      await repository.restore();
      subscriptions = SubscriptionsRepository(
        store: SubscriptionsJsonStore(
          File('${store.file.parent.path}/subscriptions.json'),
        ),
      );
      await subscriptions.restore();
      final localCopies = LocalCopiesRepository(
        LocalCopiesJsonStore(
          File('${store.file.parent.path}/local_copies.json'),
        ),
      );
      await localCopies.restore();
      final identity = await identityStore.loadOrCreate();
      terminal = TerminalIdentityRepository(
        identity: identity,
        store: identityStore,
      );
      final transferHistory = TransferHistoryRepository(
        localTerminalId: identity.terminalId,
        store: TransferHistoryJsonStore(
          File('${store.file.parent.path}/transfer_history.json'),
        ),
      );
      history = transferHistory;
      await transferHistory.restore();
      final downloadService = FileDownloadService(
        targets: LocalDownloadTargetFactory(),
        localCopies: localCopies,
        history: transferHistory,
        checkpoints: DownloadCheckpointsJsonStore(
          File('${store.file.parent.path}/download_checkpoints.json'),
        ),
      );
      final updates = SubscriptionUpdatesRepository(
        SubscriptionUpdatesJsonStore(
          File('${store.file.parent.path}/subscription_updates.json'),
        ),
      );
      await updates.restore();
      downloads = DownloadsViewModel(
        service: downloadService,
        subscriptions: subscriptions,
        updates: updates,
      );
      await downloadService.restore();
      final preferences = NotificationSettings(
        NotificationSettingsJsonStore(
          File('${store.file.parent.path}/notification_settings.json'),
        ),
      );
      await preferences.restore();
      final transferNotifications = TransferNotifications(
        history: transferHistory,
        settings: preferences,
        host: widget.notificationHost ?? WindowsNotificationHost(),
      );
      notifications = transferNotifications;
      await transferNotifications.start();
      if (!mounted || _exiting) {
        throw StateError('应用在启动过程中已关闭');
      }
      // 网络准备失败也保留结果，本机文件功能仍可启动。
      final networkPreparation =
          await (widget.networkPreparation ?? NetworkPreparation()).prepare();
      if (!mounted || _exiting) {
        throw StateError('应用在启动过程中已关闭');
      }
      runtime = _createRuntime(
        terminal,
        networkPreparation,
        repository,
        transferHistory,
      );
      final runtimeStartError = await _startRuntime(runtime);
      if (!mounted || _exiting) {
        throw StateError('应用在启动过程中已关闭');
      }
      final session = (
        sharedFiles: repository,
        subscriptions: subscriptions,
        downloads: downloads,
        history: transferHistory,
        notifications: transferNotifications,
        terminal: terminal,
        runtime: runtime,
        networkPreparation: networkPreparation,
        runtimeStartError: runtimeStartError,
      );
      _activeSession = session;
      return session;
    } catch (_) {
      try {
        await notifications?.close();
        await runtime?.close();
      } finally {
        try {
          try {
            await downloads?.close();
          } finally {
            try {
              await history?.close();
            } finally {
              await subscriptions?.close();
            }
          }
        } finally {
          try {
            await repository?.close();
          } finally {
            if (terminal != null) {
              await terminal.close();
            } else {
              await identityStore.close();
            }
          }
        }
      }
      rethrow;
    }
  }

  /// 等待进行中的网络替换清理完毕，最后释放跨运行时共用的身份锁。
  Future<void> _closeSession(AppSession session) async {
    try {
      await session.notifications.close();
      // 重试检查退出标记并清理新运行时后，才能释放共享的身份仓库。
      await _networkRetry;
      await (_activeSession ?? session).runtime.close();
    } finally {
      try {
        // 等订阅写入结束再释放目录锁，防止下一实例与旧写入并发。
        try {
          await session.downloads.close();
        } finally {
          try {
            await session.history.close();
          } finally {
            await session.subscriptions.close();
          }
        }
      } finally {
        try {
          await session.sharedFiles.close();
        } finally {
          await session.terminal.close();
        }
      }
    }
  }

  AppRuntime _createRuntime(
    TerminalIdentityRepository terminal,
    NetworkPreparationResult preparation,
    SharedFilesRepository sharedFiles,
    TransferHistoryRepository history,
  ) => AppRuntime(
    terminalRepository: terminal,
    sharedFilesRepository: sharedFiles,
    history: history,
    platform: PeerPlatform.values.firstWhere(
      (platform) => platform.name == Platform.operatingSystem,
      orElse: () => PeerPlatform.unknown,
    ),
    bindAddress: preparation.bindAddress,
    publisher: preparation.status == NetworkPreparationStatus.ready
        ? (widget.createPublisher ?? _createWindowsPublisher)(preparation)
        : null,
    discovery: preparation.status == NetworkPreparationStatus.ready
        ? (widget.createDiscovery ?? _createWindowsDiscovery)(preparation)
        : null,
  );

  Future<Object?> _startRuntime(AppRuntime runtime) async {
    try {
      await runtime.start();
      return null;
    } catch (error) {
      if (error is! SocketException &&
          runtime.publicationError == null &&
          runtime.discoveryError == null) {
        rethrow;
      }
      // 发布清理失败也保留运行时句柄；下次重试须先确认旧发布已撤销。
      try {
        await runtime.close();
      } catch (cleanupError) {
        return cleanupError;
      }
      return error;
    }
  }

  Future<void> _retryNetwork() {
    final session = _activeSession;
    if (!mounted || _exiting || session == null) return Future.value();
    final pending = _networkRetry;
    if (pending != null) return pending;
    setState(() {
      _retryingNetwork = true;
      _networkRetryError = null;
    });
    return _networkRetry = _restartNetwork(session);
  }

  Future<void> _selectNetwork(String adapterName) {
    if (!mounted || _exiting || _networkRetry != null) return Future.value();
    _selectedAdapterName = adapterName;
    _selectedAddress = null;
    return _retryNetwork();
  }

  Future<void> _selectAddress(String adapterName, String address) {
    if (!mounted || _exiting || _networkRetry != null) return Future.value();
    final preparation = _activeSession?.networkPreparation;
    // 迟到的菜单选择不得把另一张网卡上的同名地址当作原选择。
    if (preparation?.selectedInterface?.adapter.adapterName != adapterName ||
        !_addressOptions(preparation!)
            .any((option) => option.address == address)) {
      return Future.value();
    }
    _selectedAdapterName = adapterName;
    _selectedAddress = InternetAddress(address);
    return _retryNetwork();
  }

  List<AppNetworkAddressOption> _addressOptions(
    NetworkPreparationResult preparation,
  ) =>
      preparation.selectedInterface?.addressSelection.preferredCandidates.map((
        candidate,
      ) {
        final address = InternetAddress.fromRawAddress(
          candidate.address.rawAddress,
          type: candidate.address.type,
        ).address;
        return AppNetworkAddressOption(
          address: address,
          label: candidate.requiresScope
              ? '$address%${candidate.interfaceIndex}'
              : address,
        );
      }).toList() ??
      [];

  Future<void> _restartNetwork(AppSession session) async {
    AppRuntime? replacement;
    try {
      await session.runtime.close();
      if (!mounted || _exiting) return;
      final preparation =
          await (widget.networkPreparation ?? NetworkPreparation()).prepare(
            adapterName: _selectedAdapterName,
            address: _selectedAddress,
          );
      if (!mounted || _exiting) return;
      replacement = _createRuntime(
        session.terminal,
        preparation,
        session.sharedFiles,
        session.history,
      );
      final error = await _startRuntime(replacement);
      if (!mounted || _exiting) {
        await replacement.close();
        return;
      }
      final updated = (
        sharedFiles: session.sharedFiles,
        subscriptions: session.subscriptions,
        downloads: session.downloads,
        history: session.history,
        notifications: session.notifications,
        terminal: session.terminal,
        runtime: replacement,
        networkPreparation: preparation,
        runtimeStartError: error,
      );
      _activeSession = updated;
      setState(() {
        _session = Future.value(updated);
      });
    } catch (error) {
      _networkRetryError = error;
      try {
        await replacement?.close();
      } catch (cleanupError) {
        _networkRetryError = cleanupError;
      }
    } finally {
      _networkRetry = null;
      if (mounted && !_exiting) {
        setState(() => _retryingNetwork = false);
      }
    }
  }

  AppNetworkStatus _networkStatus(AppSession session) {
    if (_retryingNetwork) return AppNetworkStatus.retrying;
    if (_networkRetryError != null) return AppNetworkStatus.retryFailed;
    if (session.runtime.publicationError != null) {
      return AppNetworkStatus.publishFailed;
    }
    if (session.runtime.discoveryError != null) {
      return AppNetworkStatus.discoveryFailed;
    }
    if (session.runtimeStartError != null) return AppNetworkStatus.listenFailed;
    if (!session.runtime.isRunning) return AppNetworkStatus.stopped;
    if (session.runtime.isPublished) return AppNetworkStatus.published;
    return switch (session.networkPreparation.status) {
      NetworkPreparationStatus.ready => AppNetworkStatus.listening,
      NetworkPreparationStatus.unavailable => AppNetworkStatus.localMode,
      NetworkPreparationStatus.interfaceRequired =>
        AppNetworkStatus.interfaceRequired,
      NetworkPreparationStatus.selectedInterfaceUnavailable =>
        AppNetworkStatus.selectedInterfaceUnavailable,
      NetworkPreparationStatus.addressRequired =>
        AppNetworkStatus.addressRequired,
      NetworkPreparationStatus.selectedAddressUnavailable =>
        AppNetworkStatus.selectedAddressUnavailable,
      NetworkPreparationStatus.failed => AppNetworkStatus.preparationFailed,
    };
  }

  @override
  void dispose() {
    _exiting = true;
    _lifecycleListener.dispose();
    _desktop?.removeListener(_desktopChanged);
    _desktop?.dispose();
    unawaited(
      _shutdown().catchError((Object error) {
        debugPrint('退出清理未完成：$error');
      }),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 清理开始后不再展示可操作的业务模型，退出失败也只能重试退出。
    if (_exiting && _desktop != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_desktop!.error ?? '正在退出'),
                if (_desktop!.error != null) ...[
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _desktop!.exiting ? null : _desktop!.requestExit,
                    child: const Text('重试退出'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    return FutureBuilder<AppSession>(
      future: _session,
      builder: (context, snapshot) {
        if (snapshot.error is ExistingInstanceActivated) {
          // 成功转交是正常结束，不闪现“无法读取数据”的错误画面。
          return const SizedBox.shrink();
        }
        if (snapshot.hasData) {
          final session = _activeSession ?? snapshot.requireData;
          return StreamBuilder<PeerRegistrySnapshot>(
            stream: session.runtime.peerChanges,
            initialData: session.runtime.peerSnapshot,
            builder: (context, peerSnapshot) {
              session.downloads.updatePeers(peerSnapshot.requireData.peers);
              return AppShell(
                verifiedPeers: peerSnapshot.requireData.peers,
                sharedFilesRepository: session.sharedFiles,
                subscriptionsRepository: session.subscriptions,
                downloads: session.downloads,
                history: session.history,
                notifications: session.notifications,
                onExit: _desktop?.requestExit,
                exiting: _desktop?.exiting ?? false,
                desktopWarning:
                    _desktop?.error ??
                    (_desktop != null && !_desktop!.ready
                        ? '托盘不可用，关闭窗口将退出程序'
                        : null),
                sharedSources: session.runtime.sharedSources,
                terminalRepository: session.terminal,
                networkStatus: _networkStatus(session),
                onRetryNetwork: _retryNetwork,
                networkOptions: [
                  for (final option
                      in session.networkPreparation.selection?.options ?? [])
                    AppNetworkOption(
                      adapterName: option.adapter.adapterName,
                      name: option.adapter.friendlyName,
                      addresses: option.candidates
                          .map((candidate) => candidate.address.address)
                          .toSet()
                          .join('、'),
                    ),
                ],
                selectedNetworkAdapterName:
                    _selectedAdapterName ??
                    session
                        .networkPreparation
                        .selectedInterface
                        ?.adapter
                        .adapterName,
                onSelectNetwork: _selectNetwork,
                addressOptions: _addressOptions(session.networkPreparation),
                addressAdapterName: session
                    .networkPreparation
                    .selectedInterface
                    ?.adapter
                    .adapterName,
                selectedAddress:
                    _selectedAddress?.address ??
                    (session.networkPreparation.bindAddress == null
                        ? null
                        : InternetAddress.fromRawAddress(
                            session.networkPreparation.bindAddress!.rawAddress,
                            type: session.networkPreparation.bindAddress!.type,
                          ).address),
                onSelectAddress: _selectAddress,
              );
            },
          );
        }
        return Scaffold(
          body: Center(
            child: snapshot.hasError
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        snapshot.error is DesktopInstanceException
                            ? (snapshot.error as DesktopInstanceException)
                                  .message
                            : snapshot.error is AppAlreadyRunningException
                            ? 'NetPouch 已在运行'
                            : snapshot.error is SocketException
                            ? '无法启动本机服务'
                            : '无法读取本机数据',
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: () => setState(() {
                          _session = _restore();
                        }),
                        child: const Text('重试'),
                      ),
                    ],
                  )
                : const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
          ),
        );
      },
    );
  }
}

PeerServicePublisher? _createWindowsPublisher(
  NetworkPreparationResult preparation,
) {
  final address = preparation.bindAddress;
  if (!Platform.isWindows || address == null || address.isLoopback) return null;
  // 插件使用系统决定的发布网卡范围；HTTP 仍只监听选定地址。
  return WindowsPeerServicePublisher();
}

PeerDiscovery? _createWindowsDiscovery(NetworkPreparationResult preparation) {
  final address = preparation.bindAddress;
  if (!Platform.isWindows || address == null || address.isLoopback) return null;
  // 当前插件由系统选择浏览网卡，候选地址仍须通过元数据核验。
  return WindowsPeerDiscovery();
}
