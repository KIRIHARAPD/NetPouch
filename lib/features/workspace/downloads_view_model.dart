import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/models/file_subscription.dart';
import '../../core/models/peer.dart';
import '../../core/transfer/download_models.dart';
import '../../core/transfer/file_download_service.dart';
import '../../platform/download_location_picker.dart';
import '../../platform/local_download_target.dart';

enum DownloadPhase {
  choosing,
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
      phase == DownloadPhase.choosing ||
      phase == DownloadPhase.downloading ||
      phase == DownloadPhase.saving;
  String get label => switch (phase) {
    DownloadPhase.choosing => '选择保存位置',
    DownloadPhase.downloading => '$received / $total B',
    DownloadPhase.paused => '已暂停 · $received / $total B',
    DownloadPhase.awaitingSave => error == null ? '待保存' : '保存失败',
    DownloadPhase.saving => '保存中',
    DownloadPhase.completed => '已下载',
    DownloadPhase.failed => '下载失败',
    DownloadPhase.cancelled => '已取消',
  };
}

/// 应用会话持有单任务下载，页面切换不取消任务；退出主动关闭请求与临时文件。
class DownloadsViewModel extends ChangeNotifier {
  DownloadsViewModel({
    FileDownloadService? service,
    DownloadLocationPicker? picker,
  }) : _service =
           service ??
           FileDownloadService(targets: LocalDownloadTargetFactory()),
       _picker = picker ?? DownloadLocationPicker();
  final FileDownloadService _service;
  final DownloadLocationPicker _picker;
  final _states = <(String, String), DownloadState>{};
  final _versions = <(String, String), String>{};
  (String, String)? _active;
  TransferCancellation? _cancellation;
  bool _disposed = false;
  Future<void>? _closing;
  bool get busy => _active != null;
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
    if (_disposed || busy || !readyToSave(subscription)) return;
    final key = subscription.key;
    final previous = state(subscription)!;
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
    if (subscription.key == _active) _cancellation?.pause();
  }

  Future<void> cancel(FileSubscription subscription) async {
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
    } catch (_) {
      final old = state(subscription);
      if (!_disposed) {
        _states[subscription.key] = DownloadState(
          readyToSave(subscription)
              ? DownloadPhase.awaitingSave
              : DownloadPhase.paused,
          received: old?.received ?? 0,
          total: old?.total ?? 0,
          path: old?.path,
          error: '无法清理临时文件，请重试取消',
        );
      }
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> download(FileSubscription subscription, Peer peer) async {
    if (_disposed || busy) return;
    final key = subscription.key;
    final previous = state(subscription);
    final partial = _service.paused(
      subscription.sourceTerminalId,
      subscription.file.shareId,
      subscription.file.version,
    );
    final cancellation = TransferCancellation();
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
      final destination =
          partial?.destination ?? await _picker.choose(subscription.file.name);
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
      final receipt = await _service.download(
        peer,
        subscription.file,
        destination: destination,
        resume: partial != null,
        cancellation: cancellation,
        onProgress: (received, total) {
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
                : '无法完成下载，请检查网络和保存位置后重试');
        _states[key] = DownloadState(
          checkpoint != null
              ? checkpoint.readyToSave
                    ? DownloadPhase.awaitingSave
                    : DownloadPhase.paused
              : cancellation.isCancelled && !cancellation.isPaused
              ? DownloadPhase.cancelled
              : DownloadPhase.failed,
          received: checkpoint?.received ?? 0,
          total: subscription.file.sizeBytes,
          path: checkpoint?.destination,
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

  Future<void> close() {
    if (_closing != null) return _closing!;
    _disposed = true;
    // 是否在退出时保留进度由下载服务决定，避免先发取消令牌误删持久任务。
    return _closing = () async {
      await _service.close();
      super.dispose();
    }();
  }
}
