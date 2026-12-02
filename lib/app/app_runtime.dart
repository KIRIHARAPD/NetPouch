import 'dart:async';
import 'dart:io';

import '../core/discovery/peer_registry.dart';
import '../core/discovery/peer_resolver.dart';
import '../core/models/peer.dart';
import '../core/models/peer_address.dart';
import '../core/models/peer_discovery_event.dart';
import '../core/ports/peer_discovery.dart';
import '../core/ports/source_file_watcher.dart';
import '../core/ports/peer_service_publisher.dart';
import '../core/protocol/local_http_server.dart';
import '../core/protocol/terminal_metadata.dart';
import '../core/protocol/shared_catalog.dart';
import '../core/sharing/shared_files_repository.dart';
import '../core/sharing/shared_sources_service.dart';
import '../core/sharing/shared_source_inspector.dart';
import '../core/sharing/source_file_inspector.dart';
import '../core/transfer/file_content_sender.dart';
import '../core/transfer/transfer_history_repository.dart';
import '../platform/local_source_file_access.dart';
import '../platform/local_source_file_watcher.dart';
import '../core/terminal/terminal_identity_repository.dart';

/// 持有应用级服务，其生命周期不依赖当前显示的页面。
class AppRuntime {
  AppRuntime({
    required TerminalIdentityRepository terminalRepository,
    required PeerPlatform platform,
    SharedFilesRepository? sharedFilesRepository,
    SourceFileInspector? sourceInspector,
    SourceFileWatcher? sourceWatcher,
    int port = 0,
    InternetAddress? bindAddress,
    this._publisher,
    this._discovery,
    PeerRegistry? peerRegistry,
    TransferHistoryRepository? history,
  }) : _terminalId = terminalRepository.identity.terminalId,
       _peerRegistry =
           peerRegistry ??
           PeerRegistry(
             resolve: PeerResolver(
               localTerminalId: terminalRepository.identity.terminalId,
             ).resolve,
           ) {
    _sharedSources = sharedFilesRepository == null
        ? null
        : SharedSourcesService(
            repository: sharedFilesRepository,
            inspector: SharedSourceInspector(
              repository: sharedFilesRepository,
              inspector:
                  sourceInspector ??
                  SourceFileInspector(access: LocalSourceFileAccess()),
            ),
            watcher: sourceWatcher ?? LocalSourceFileWatcher(),
          );
    _server = LocalHttpServer(
      contentHandler: sharedFilesRepository == null
          ? null
          : (_contentSender = FileContentSender(
              repository: sharedFilesRepository,
              access: LocalSourceFileAccess(),
              terminalId: _terminalId,
              history: history,
              isAvailable: (id) =>
                  _sharedSources?.statusOf(id) == SharedSourceStatus.ready,
              sourceRevision: (id) => _sharedSources?.readToken(id),
            )).handle,
      port: port,
      bindAddress: bindAddress,
      metadataProvider: () => TerminalMetadata.fromIdentity(
        terminalRepository.identity,
        platform: platform,
      ),
      catalogProvider: sharedFilesRepository == null
          ? null
          : () => SharedCatalog(
              terminalId: terminalRepository.identity.terminalId,
              files: _sharedSources!.catalogFiles,
            ),
    );
  }

  late final LocalHttpServer _server;
  late final SharedSourcesService? _sharedSources;
  SharedSourcesService? get sharedSources => _sharedSources;
  Future<void>? _sourcesClosing;
  FileContentSender? _contentSender;
  Future<void>? _contentClosing;
  // 注入后由运行时负责关闭；身份仓库仍由启动组件持有。
  final PeerServicePublisher? _publisher;
  final PeerDiscovery? _discovery;
  final String _terminalId;
  // 注入后由运行时独占并关闭，不能在多个运行时之间共享。
  final PeerRegistry _peerRegistry;
  StreamSubscription<PeerDiscoveryEvent>? _discoveryEvents;
  Object? _discoveryRound;
  Object? _discoveryError;
  Future<void> _pending = Future.value();
  Future<void>? _closing;
  bool _closeRequested = false;
  bool _ready = false;
  bool _needsUnpublish = false;
  bool _needsDiscoveryStop = false;
  Object? _publicationError;

  /// 最近一次发布尝试的原始错误；保留到下一次实际发布尝试。
  Object? get publicationError => _publicationError;

  Object? get discoveryError => _discoveryError;
  PeerRegistrySnapshot get peerSnapshot => _peerRegistry.snapshot;
  Stream<PeerRegistrySnapshot> get peerChanges => _peerRegistry.changes;

  /// 原生注册完成且运行时仍在运行，不表示已验证对端能连接。
  bool get isPublished => isRunning && (_publisher?.isPublished ?? false);

  /// HTTP、所配置的服务发布及设备浏览全部启动成功后，运行时才就绪。
  bool get isRunning => _ready && _server.isRunning;
  PeerAddress? get address => isRunning ? _server.address : null;

  Future<PeerAddress> start() async {
    if (_closeRequested) throw StateError('应用运行时已关闭');
    return _enqueue(() async {
      if (isRunning && _discoveryError == null) return _server.address!;
      _ready = false;
      try {
        await _stopDiscovery();
      } catch (_) {
        try {
          await _unpublish();
        } finally {
          await _server.stop();
        }
        rethrow;
      }
      // 上次发布的撤销未确认时，先清理，不能另开一个监听器继续发布。
      try {
        await _unpublish();
      } catch (_) {
        await _server.stop();
        rethrow;
      }
      final address = await _server.start();
      try {
        final publisher = _publisher;
        if (publisher != null) {
          _needsUnpublish = true;
          _publicationError = null;
          try {
            await publisher.publish(
              terminalId: _terminalId,
              port: address.port,
            );
          } catch (error) {
            _publicationError = error;
            rethrow;
          }
        }
        final discovery = _discovery;
        if (discovery != null) {
          _needsDiscoveryStop = true;
          _discoveryError = null;
          final round = Object();
          _discoveryRound = round;
          try {
            _discoveryEvents = discovery.events.listen(
              (event) {
                if (!_isCurrentRound(round)) return;
                unawaited(
                  Future<void>.sync(
                    () => _peerRegistry.handle(event),
                  ).catchError((Object error) => _failDiscovery(round, error)),
                );
              },
              onError: (Object error, StackTrace _) =>
                  _failDiscovery(round, error),
              onDone: () => _failDiscovery(round, StateError('设备发现事件流意外结束')),
            );
            await discovery.start();
            if (!_closeRequested && !identical(_discoveryRound, round)) {
              throw _discoveryError ?? StateError('设备浏览启动已失效');
            }
          } catch (error) {
            _discoveryError = error;
            rethrow;
          }
        }
        if (!_closeRequested) _sharedSources?.start();
        _ready = true;
        return address;
      } catch (_) {
        // 某项清理失败时仍继续清理其余服务，未完成的操作保留标记。
        try {
          await _stopDiscovery();
        } finally {
          try {
            await _unpublish();
          } finally {
            await _server.stop();
          }
        }
        rethrow;
      }
    });
  }

  Future<void> _stopDiscovery() async {
    try {
      await _cancelDiscoveryEvents();
    } finally {
      if (_needsDiscoveryStop) {
        await _discovery!.stop();
        _needsDiscoveryStop = false;
      }
    }
  }

  bool _isCurrentRound(Object round) =>
      !_closeRequested && identical(_discoveryRound, round);

  void _failDiscovery(Object round, Object error) {
    if (!_isCurrentRound(round)) return;
    _discoveryError = error;
    _invalidateDiscovery();
  }

  void _invalidateDiscovery() {
    _discoveryRound = null;
    _peerRegistry.clear();
  }

  Future<void> _cancelDiscoveryEvents() async {
    _invalidateDiscovery();
    final subscription = _discoveryEvents;
    if (subscription == null) return;
    await subscription.cancel();
    _discoveryEvents = null;
  }

  Future<void> _unpublish() async {
    if (!_needsUnpublish) return;
    await _publisher!.unpublish();
    _needsUnpublish = false;
  }

  // 关闭请求立即阻止新启动，依次关闭浏览、发布器和 HTTP。
  Future<void> close() {
    if (!_closeRequested) {
      _closeRequested = true;
      _sourcesClosing = _sharedSources?.close();
      _contentClosing = _contentSender?.close();
      _invalidateDiscovery();
    }
    return _closing ??=
        _enqueue(() async {
          _ready = false;
          try {
            try {
              await _cancelDiscoveryEvents();
            } finally {
              await _discovery?.close();
              _needsDiscoveryStop = false;
            }
          } finally {
            try {
              await _peerRegistry.close();
            } finally {
              try {
                await _publisher?.close();
                _needsUnpublish = false;
              } finally {
                try {
                  await _server.stop();
                } finally {
                  try {
                    await _sourcesClosing;
                  } finally {
                    await _contentClosing;
                  }
                }
              }
            }
          }
        }).catchError((Object error, StackTrace stack) {
          _closing = null;
          Error.throwWithStackTrace(error, stack);
        });
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final operation = _pending.then((_) => action());
    _pending = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return operation;
  }
}
