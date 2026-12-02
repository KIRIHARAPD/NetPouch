import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/file_subscription.dart';
import '../../core/models/peer.dart';
import '../../core/transfer/download_models.dart';
import '../../core/transfer/file_download_service.dart';
import '../../core/transfer/download_task_queue.dart';
import '../../core/transfer/download_storage_error.dart';
import '../../platform/download_location_picker.dart';
import '../../platform/local_download_target.dart';
import '../../platform/local_source_file_access.dart';
import '../../core/models/local_copy.dart';
import '../../core/models/source_file_snapshot.dart';
import '../../core/sharing/source_file_inspector.dart';
import '../../core/transfer/local_copy_inspector.dart';
import '../../core/models/subscription_update.dart';
import '../../core/protocol/shared_catalog.dart';
import '../../core/subscriptions/subscriptions_repository.dart';
import '../../core/subscriptions/subscription_updates_repository.dart';
import '../../core/models/file_replacement.dart';
import '../../core/ports/file_replacement_service.dart';
import '../../platform/windows_file_replacement.dart';

part 'subscription_update_actions.dart';

enum DownloadPhase {
  queued,
  retrying,
  choosing,
  confirming,
  downloading,
  paused,
  awaitingSave,
  saving,
  completed,
  failed,
  cancelled,
}

/// 下载展示状态不混入订阅登记版本；可恢复进度从独立检查点读取。
class DownloadState {
  const DownloadState(
    this.phase, {
    this.received = 0,
    this.total = 0,
    this.path,
    this.error,
  });
  final DownloadPhase phase;
  final int received;
  final int total;
  final String? path;
  final String? error;
  bool get active =>
      phase == DownloadPhase.queued ||
      phase == DownloadPhase.retrying ||
      phase == DownloadPhase.choosing ||
      phase == DownloadPhase.confirming ||
      phase == DownloadPhase.downloading ||
      phase == DownloadPhase.saving;
  String get label => switch (phase) {
    DownloadPhase.queued => '排队中',
    DownloadPhase.retrying => '等待重试',
    DownloadPhase.choosing => '选择保存位置',
    DownloadPhase.confirming => '确认覆盖',
    DownloadPhase.downloading => '$received / $total B',
    DownloadPhase.paused => '已暂停 · $received / $total B',
    DownloadPhase.awaitingSave => error == null ? '待保存' : '保存失败',
    DownloadPhase.saving => '保存中',
    DownloadPhase.completed => '已下载',
    DownloadPhase.failed => '下载失败',
    DownloadPhase.cancelled => '已取消',
  };
}

/// 应用会话持有串行下载队列，页面切换不取消；退出撤销等待并中断运行请求和退避。
class DownloadsViewModel extends ChangeNotifier {
  DownloadsViewModel({
    FileDownloadService? service,
    DownloadLocationPicker? picker,
    LocalCopyInspector? copyInspector,
    FileReplacementService? replacements,
    this._subscriptions,
    this._updates,
    int maxWaiting = 8,
    this.maxNetworkRetries = 2,
    this.retryBaseDelay = const Duration(seconds: 1),
  }) : _replacements = replacements ?? WindowsFileReplacement(),
       _service =
           service ??
           FileDownloadService(targets: LocalDownloadTargetFactory()),
       _picker = picker ?? DownloadLocationPicker(),
       _copyInspector =
           copyInspector ??
           LocalCopyInspector(
             SourceFileInspector(access: LocalSourceFileAccess()),
           ),
       _queue = DownloadTaskQueue(maxWaiting: maxWaiting) {
    if (maxNetworkRetries < 0 ||
        maxNetworkRetries > 2 ||
        retryBaseDelay < Duration.zero) {
      throw ArgumentError('网络重试次数须为零至两次，间隔不能为负数');
    }
  }
  final FileDownloadService _service;
  final FileReplacementService _replacements;
  final _replacementReads = <Future<void>>{};
  final _backupPaths = <(String, String), String>{};
  final SubscriptionsRepository? _subscriptions;
  final SubscriptionUpdatesRepository? _updates;
  final _updateStates = <(String, String), DownloadState>{};
  final _updateRuns = <Future<void>>{};
  final DownloadLocationPicker _picker;
  final DownloadTaskQueue _queue;
  final LocalCopyInspector _copyInspector;
  final _copyStates = <LocalCopy, LocalCopyStatus>{};
  final _copyTokens = <LocalCopy, SourceInspectionCancellation>{};
  final _copyChecks = <LocalCopy, Future<void>>{};
  final int maxNetworkRetries;
  final Duration retryBaseDelay;
  Map<String, Peer>? _peers;
  final _states = <(String, String), DownloadState>{};
  final _versions = <(String, String), String>{};
  (String, String)? _active;
  TransferCancellation? _cancellation;
  bool _disposed = false;
  Future<void>? _closing;
  bool get busy => _queue.busy;
  int get waitingCount => _queue.waitingCount;

  // 同库扩展只处理业务流程，由模型实例负责派发展示通知。
  void _notifyUpdate() {
    if (!_disposed) notifyListeners();
  }

  LocalCopy? _localCopy(FileSubscription subscription) {
    final copy = _service.localCopies?.latest(
      subscription.sourceTerminalId,
      subscription.file.shareId,
      subscription.file.version,
    );
    final download = state(subscription);
    // 新路径基线保存失败时，不能借用同版本旧路径的摘要检查新副本。
    if (copy != null &&
        download?.phase == DownloadPhase.completed &&
        File(download!.path!).absolute.path != copy.path) {
      return null;
    }
    return copy;
  }

  LocalCopyStatus? localCopyStatus(FileSubscription subscription) {
    final copy = _localCopy(subscription);
    return copy == null ? null : _copyStates[copy] ?? LocalCopyStatus.unchecked;
  }

  /// 本地检查对应的已提交路径；暂停任务的目标位置不等同于已下载副本。
  String? localCopyPath(FileSubscription subscription) =>
      _localCopy(subscription)?.path;

  bool canCheckLocalCopy(FileSubscription subscription) =>
      !_disposed &&
      _localCopy(subscription) != null &&
      !(state(subscription)?.active ?? false) &&
      _copyChecks.length < 2 &&
      !_copyChecks.containsKey(_localCopy(subscription));

  /// 用户主动检查；最多同时读取两个文件，退出时取消并等待读取句柄释放。
  /// 只接受同一基线的结果，另存或重新接收后的旧检查不能变成新副本的结论。
  Future<void> checkLocalCopy(FileSubscription subscription) {
    final copy = _localCopy(subscription);
    if (copy == null || !canCheckLocalCopy(subscription)) return Future.value();
    final token = SourceInspectionCancellation();
    _copyTokens[copy] = token;
    _copyStates[copy] = LocalCopyStatus.checking;
    final operation = () async {
      try {
        final result = await _copyInspector.check(copy, token);
        if (!_disposed &&
            !token.isCancelled &&
            identical(copy, _localCopy(subscription))) {
          _copyStates[copy] = result;
        }
      } catch (_) {
        if (!_disposed && !token.isCancelled) {
          _copyStates[copy] = LocalCopyStatus.unavailable;
        }
      } finally {
        _copyTokens.remove(copy);
        _copyChecks.remove(copy);
        if (!_disposed) notifyListeners();
      }
    }();
    _copyChecks[copy] = operation;
    notifyListeners();
    return operation;
  }

  /// 只更新可达资料，不自动启动暂停任务；排队开始及重试时重新按 ID 取地址。
  void updatePeers(Iterable<Peer> peers) {
    _peers = {for (final peer in peers) peer.terminalId: peer};
  }

  Peer _currentPeer(FileSubscription subscription, Peer fallback) {
    final current = _peers == null
        ? fallback
        : _peers![subscription.sourceTerminalId];
    if (current == null || !current.isOnline) {
      throw const DownloadException('来源当前不可达，请重新发现后重试');
    }
    return current;
  }

  Future<void> _submit(
    FileSubscription subscription,
    Future<void> Function(DownloadState? previous) run,
  ) {
    if (_disposed ||
        _queue.contains(subscription.key) ||
        hasPendingUpdate(subscription)) {
      return Future.value();
    }
    final previous = state(subscription);
    final ticket = _queue.submit(
      subscription.key,
      () => run(previous),
      onRemoved: () {
        if (previous == null) {
          _states.remove(subscription.key);
        } else {
          _states[subscription.key] = previous;
        }
      },
    );
    if (ticket.admission == DownloadAdmission.waiting ||
        ticket.admission == DownloadAdmission.full) {
      _versions[subscription.key] = subscription.file.version;
      _states[subscription.key] = DownloadState(
        ticket.admission == DownloadAdmission.waiting
            ? DownloadPhase.queued
            : previous?.phase ?? DownloadPhase.failed,
        received: previous?.received ?? 0,
        total: subscription.file.sizeBytes,
        path: previous?.path,
        error: ticket.admission == DownloadAdmission.full
            ? '等待任务已满，请稍后重试'
            : null,
      );
      notifyListeners();
    }
    return ticket.done;
  }

  DownloadState? state(FileSubscription subscription) {
    if (_versions[subscription.key] == subscription.file.version &&
        _states.containsKey(subscription.key)) {
      return _states[subscription.key];
    }
    final saved = _service.paused(
      subscription.sourceTerminalId,
      subscription.file.shareId,
      subscription.file.version,
    );
    if (saved != null) {
      return DownloadState(
        saved.readyToSave ? DownloadPhase.awaitingSave : DownloadPhase.paused,
        received: saved.received,
        total: saved.total,
        path: saved.destination,
        error: saved.recoveryError,
      );
    }
    final receipt = _service.recovered(
      subscription.sourceTerminalId,
      subscription.file.shareId,
      subscription.file.version,
    );
    if (receipt != null) {
      return DownloadState(
        DownloadPhase.completed,
        received: receipt.sizeBytes,
        total: receipt.sizeBytes,
        path: receipt.path,
        error: _service.persistenceWarning,
      );
    }
    return null;
  }

  bool canResume(FileSubscription subscription) =>
      _service.paused(
        subscription.sourceTerminalId,
        subscription.file.shareId,
        subscription.file.version,
      ) !=
      null;

  bool readyToSave(FileSubscription subscription) =>
      _service
          .paused(
            subscription.sourceTerminalId,
            subscription.file.shareId,
            subscription.file.version,
          )
          ?.readyToSave ??
      false;

  /// 保存重试直接使用本地内容；另存选择取消时恢复原状态，不丢弃待保存文件。
  Future<void> save(
    FileSubscription subscription, {
    bool chooseLocation = false,
  }) async {
    if (!readyToSave(subscription)) return;
    return _submit(
      subscription,
      (previous) => _save(
        subscription,
        chooseLocation: chooseLocation,
        previous: previous!,
      ),
    );
  }

  Future<void> _save(
    FileSubscription subscription, {
    required bool chooseLocation,
    required DownloadState previous,
  }) async {
    if (_disposed) return;
    final key = subscription.key;
    final token = TransferCancellation();
    _active = key;
    _cancellation = token;
    _versions[key] = subscription.file.version;
    _states[key] = DownloadState(
      chooseLocation ? DownloadPhase.choosing : DownloadPhase.saving,
      received: previous.received,
      total: previous.total,
      path: previous.path,
    );
    notifyListeners();
    try {
      final destination = chooseLocation
          ? await _picker.choose(subscription.file.name)
          : null;
      if (_disposed) return;
      token.check();
      if (chooseLocation && destination == null) {
        _states[key] = previous;
        return;
      }
      _states[key] = DownloadState(
        DownloadPhase.saving,
        received: previous.received,
        total: previous.total,
        path: previous.path,
      );
      notifyListeners();
      final receipt = await _service.saveCompleted(
        subscription.sourceTerminalId,
        subscription.file.shareId,
        subscription.file.version,
        destination: destination,
        cancellation: token,
      );
      if (!_disposed) {
        _states[key] = DownloadState(
          DownloadPhase.completed,
          received: receipt.sizeBytes,
          total: receipt.sizeBytes,
          path: receipt.path,
          error: _service.persistenceWarning,
        );
      }
    } catch (error) {
      if (token.isCancelled && !token.isPaused) {
        try {
          await _service.discard(
            subscription.sourceTerminalId,
            subscription.file.shareId,
            subscription.file.version,
          );
        } catch (_) {
          // 清理失败仍保留任务，供界面再次取消；不把它当作已经成功撤销。
        }
      }
      final partial = _service.paused(
        subscription.sourceTerminalId,
        subscription.file.shareId,
        subscription.file.version,
      );
      if (!_disposed) {
        _states[key] = DownloadState(
          partial == null
              ? DownloadPhase.cancelled
              : DownloadPhase.awaitingSave,
          received: partial?.received ?? 0,
          total: previous.total,
          path: partial?.destination,
          error: partial == null
              ? null
              : partial.recoveryError ??
                    (error is DownloadException
                        ? error.message
                        : '无法保存文件，请重试或另存'),
        );
      }
    } finally {
      _active = null;
      _cancellation = null;
      if (!_disposed) notifyListeners();
    }
  }

  void pause(FileSubscription subscription) {
    if (_queue.remove(subscription.key)) {
      final previous = state(subscription);
      _versions[subscription.key] = subscription.file.version;
      _states[subscription.key] = DownloadState(
        readyToSave(subscription)
            ? DownloadPhase.awaitingSave
            : DownloadPhase.paused,
        received: previous?.received ?? 0,
        total: subscription.file.sizeBytes,
        path: previous?.path,
      );
      notifyListeners();
      return;
    }
    if (subscription.key == _active) _cancellation?.pause();
  }

  Future<void> cancel(FileSubscription subscription) async {
    _queue.remove(subscription.key);
    if (subscription.key == _active) {
      _cancellation?.cancel();
      return;
    }
    _versions[subscription.key] = subscription.file.version;
    try {
      await _service.discard(
        subscription.sourceTerminalId,
        subscription.file.shareId,
        subscription.file.version,
      );
      if (!_disposed) {
        _versions[subscription.key] = subscription.file.version;
        _states[subscription.key] = const DownloadState(
          DownloadPhase.cancelled,
        );
      }
    } catch (error) {
      final old = state(subscription);
      if (!_disposed) {
        _states[subscription.key] = DownloadState(
          readyToSave(subscription)
              ? DownloadPhase.awaitingSave
              : DownloadPhase.paused,
          received: old?.received ?? 0,
          total: old?.total ?? 0,
          path: old?.path,
          error: error is DownloadStorageException
              ? error.message
              : '无法清理临时文件，请重试取消',
        );
      }
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> download(FileSubscription subscription, Peer peer) async {
    return _submit(
      subscription,
      (previous) => _download(subscription, peer, previous),
    );
  }

  Future<void> _download(
    FileSubscription subscription,
    Peer peer,
    DownloadState? previous,
  ) async {
    if (_disposed) return;
    final key = subscription.key;
    final partial = _service.paused(
      subscription.sourceTerminalId,
      subscription.file.shareId,
      subscription.file.version,
    );
    final cancellation = TransferCancellation();
    String? selectedDestination =
        partial?.destination ??
        (previous?.phase == DownloadPhase.paused ? previous?.path : null);
    _active = key;
    _cancellation = cancellation;
    _versions[key] = subscription.file.version;
    _states[key] = partial == null
        ? const DownloadState(DownloadPhase.choosing)
        : DownloadState(
            DownloadPhase.downloading,
            received: partial.received,
            total: partial.total,
            path: partial.destination,
          );
    notifyListeners();
    try {
      if (peer.terminalId != subscription.sourceTerminalId) {
        throw const DownloadException('下载来源与订阅不匹配');
      }
      _currentPeer(subscription, peer);
      final destination =
          selectedDestination ?? await _picker.choose(subscription.file.name);
      selectedDestination = destination;
      if (_disposed) return;
      if (destination == null) {
        if (previous == null) {
          _states.remove(key);
        } else {
          _states[key] = previous;
        }
        return;
      }
      cancellation.check();
      _states[key] = DownloadState(
        DownloadPhase.downloading,
        received: partial?.received ?? 0,
        path: destination,
        total: subscription.file.sizeBytes,
      );
      notifyListeners();
      final receipt = await _downloadWithRetries(
        subscription,
        peer,
        cancellation,
        destination,
        (received, total) {
          if (_disposed) return;
          _states[key] = DownloadState(
            DownloadPhase.downloading,
            received: received,
            total: total,
            path: destination,
          );
          notifyListeners();
        },
      );
      if (!_disposed) {
        _states[key] = DownloadState(
          DownloadPhase.completed,
          received: receipt.sizeBytes,
          total: receipt.sizeBytes,
          path: receipt.path,
          error: _service.persistenceWarning,
        );
      }
    } catch (error) {
      if (!_disposed) {
        final ios =
            peer.platform == PeerPlatform.ios ||
            peer.platform == PeerPlatform.ipados;
        final checkpoint = _service.paused(
          subscription.sourceTerminalId,
          subscription.file.shareId,
          subscription.file.version,
        );
        final message =
            checkpoint?.recoveryError ??
            (cancellation.isPaused && checkpoint != null
                ? '下载已暂停'
                : cancellation.isCancelled && !cancellation.isPaused
                ? '下载已取消'
                : ios &&
                      (error is SocketException ||
                          error is TimeoutException ||
                          error is HttpException)
                ? '下载已中断，请让 iOS 提供方将应用切换到前台，并保持到下载完成'
                : error is DownloadException
                ? error.message
                : error is TimeoutException
                ? '来源长时间未响应，请检查网络后重试'
                : error is SocketException || error is HttpException
                ? '连接已中断或来源不可达，请检查网络后重试'
                : '无法完成下载，请检查网络和保存位置后重试');
        _states[key] = DownloadState(
          checkpoint != null
              ? checkpoint.readyToSave
                    ? DownloadPhase.awaitingSave
                    : DownloadPhase.paused
              : cancellation.isPaused
              ? DownloadPhase.paused
              : cancellation.isCancelled
              ? DownloadPhase.cancelled
              : DownloadPhase.failed,
          received: checkpoint?.received ?? 0,
          total: subscription.file.sizeBytes,
          path: checkpoint?.destination ?? selectedDestination,
          // 主动暂停已有进度行说明，无须再弹出一条异常消息。
          error:
              cancellation.isPaused &&
                  checkpoint != null &&
                  checkpoint.recoveryError == null
              ? null
              : message,
        );
      }
    } finally {
      _active = null;
      _cancellation = null;
      if (!_disposed) notifyListeners();
    }
  }

  Future<DownloadReceipt> _downloadWithRetries(
    FileSubscription subscription,
    Peer fallback,
    TransferCancellation token,
    String destination,
    void Function(int, int) onProgress, {
    void Function(DownloadState)? retryState,
    String? taskId,
    bool staging = false,
  }) async {
    // 在重试循环外确定任务号，即使首次连接没有留下断点也能关联下一次请求。
    final operationId =
        taskId ??
        _service.taskIdFor(
          subscription.sourceTerminalId,
          subscription.file.shareId,
          subscription.file.version,
        ) ??
        const Uuid().v4();
    for (var attempt = 0; ; attempt++) {
      token.check();
      final peer = _currentPeer(subscription, fallback);
      try {
        return await _service.download(
          peer,
          subscription.file,
          destination: destination,
          resume: canResume(subscription),
          cancellation: token,
          onProgress: onProgress,
          taskId: operationId,
          staging: staging,
        );
      } catch (error) {
        token.check();
        final networkError =
            error is SocketException ||
            error is HttpException ||
            error is TimeoutException;
        final ios =
            peer.platform == PeerPlatform.ios ||
            peer.platform == PeerPlatform.ipados;
        if (!networkError || ios || attempt >= maxNetworkRetries) rethrow;
        final delay = retryBaseDelay * (1 << attempt);
        final partial = _service.paused(
          subscription.sourceTerminalId,
          subscription.file.shareId,
          subscription.file.version,
        );
        final retrying = DownloadState(
          DownloadPhase.retrying,
          received: partial?.received ?? 0,
          total: subscription.file.sizeBytes,
          path: destination,
          error:
              '网络中断，将在 ${delay.inSeconds} 秒后重试（${attempt + 1}/$maxNetworkRetries）',
        );
        if (retryState != null) {
          retryState(retrying);
        } else {
          _states[subscription.key] = retrying;
        }
        if (!_disposed) notifyListeners();
        await _waitRetry(delay, token);
      }
    }
  }

  /// 退避计时可立即被暂停、取消或退出打断，不额外保留 HTTP 连接。
  Future<void> _waitRetry(Duration delay, TransferCancellation token) async {
    final ready = Completer<void>();
    final timer = Timer(delay, ready.complete);
    final unregister = token.listen(() {
      if (!ready.isCompleted) ready.complete();
    });
    try {
      await ready.future;
      token.check();
    } finally {
      timer.cancel();
      unregister();
    }
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _disposed = true;
    for (final token in _copyTokens.values) {
      token.cancel();
    }
    _queue.close();
    if (_service.checkpoints == null) {
      _cancellation?.cancel();
    } else {
      _cancellation?.pause();
    }
    // 中断退避等待；持久服务使用暂停，避免退出时把可恢复内容当成取消删除。
    return _closing = () async {
      await _service.close();
      await Future.wait(_replacementReads.toList());
      await Future.wait(_updateRuns.toList());
      await _updates?.close();
      await Future.wait(_copyChecks.values.toList());
      super.dispose();
    }();
  }
}
