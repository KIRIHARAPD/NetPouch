part of 'downloads_view_model.dart';

/// 新版接收与普通下载共用运行槽和接收服务，但进度与恢复意图不覆盖旧订阅。
extension SubscriptionUpdateActions on DownloadsViewModel {
  String? replacementBackupPath(FileSubscription subscription) =>
      _backupPaths[subscription.key];

  Future<ReplacementApproval> _readReplacement(
    String path,
    TransferCancellation token,
  ) => _trackReplacement(_replacements.inspect(path, token));

  // 退出等磁盘读取或准备结束，但不等待用户停留在确认弹窗上。
  Future<T> _trackReplacement<T>(Future<T> reading) async {
    final settled = reading.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    _replacementReads.add(settled);
    try {
      return await reading;
    } finally {
      _replacementReads.remove(settled);
    }
  }

  bool get supportsSubscriptionUpdates =>
      _updates != null &&
      _subscriptions != null &&
      _service.localCopies != null;

  SubscriptionUpdate? updateTask(FileSubscription subscription) {
    final task = _updates?.find(subscription.key);
    // 文件和登记都完成、仅清理记录失败时，新订阅不能被旧任务阻塞。
    return task?.file.version == subscription.file.version ? null : task;
  }

  bool hasPendingUpdate(FileSubscription subscription) =>
      updateTask(subscription) != null ||
      _updateStates.containsKey(subscription.key);

  DownloadReceipt? _updateReceipt(SubscriptionUpdate task) {
    final key = task.downloadKey;
    final receipt = _service.recovered(key.$1, key.$2, key.$3);
    return receipt != null &&
            File(receipt.path).absolute.path == task.destination
        ? receipt
        : null;
  }

  DownloadState? updateState(FileSubscription subscription) {
    final memory = _updateStates[subscription.key];
    if (memory != null) return memory;
    final task = updateTask(subscription);
    if (task == null) return null;
    final key = task.downloadKey;
    final partial = _service.paused(key.$1, key.$2, key.$3);
    final receipt = _updateReceipt(task);
    return DownloadState(
      receipt != null
          ? DownloadPhase.completed
          : partial?.readyToSave == true
          ? DownloadPhase.awaitingSave
          : DownloadPhase.paused,
      received: receipt?.sizeBytes ?? partial?.received ?? 0,
      total: task.file.sizeBytes,
      path: receipt?.path ?? partial?.destination ?? task.destination,
      error: partial?.recoveryError,
    );
  }

  /// 新请求只在用户选好位置后落盘。继续既有任务时固定原新版，不追随来源的后续版本。
  Future<bool> saveUpdateAs(
    FileSubscription subscription, {
    SharedFileMetadata? latest,
    Peer? peer,
    bool chooseLocation = false,
    bool Function()? isCurrent,
    bool overwrite = false,
    Future<bool> Function(ReplacementApproval approval, bool locallyModified)?
    confirmOverwrite,
  }) async {
    if (!supportsSubscriptionUpdates ||
        _disposed ||
        _queue.contains(subscription.key)) {
      return false;
    }
    if (canResume(subscription)) {
      _updateStates[subscription.key] = const DownloadState(
        DownloadPhase.failed,
        error: '请先完成或取消旧版本下载，再处理更新',
      );
      _notifyUpdate();
      return false;
    }
    final previous = _updateStates[subscription.key];
    var succeeded = false;
    final ticket = _queue.submit(
      subscription.key,
      () async {
        await _runUpdate(
          subscription,
          latest,
          peer,
          chooseLocation,
          isCurrent,
          overwrite,
          confirmOverwrite,
          (value) => succeeded = value,
        );
      },
      onRemoved: () {
        if (previous == null) {
          _updateStates.remove(subscription.key);
        } else {
          _updateStates[subscription.key] = previous;
        }
      },
    );
    if (ticket.admission == DownloadAdmission.waiting ||
        ticket.admission == DownloadAdmission.full) {
      _updateStates[subscription.key] = DownloadState(
        ticket.admission == DownloadAdmission.waiting
            ? DownloadPhase.queued
            : DownloadPhase.failed,
        error: ticket.admission == DownloadAdmission.full
            ? '等待任务已满，请稍后重试'
            : null,
      );
      _notifyUpdate();
    }
    await ticket.done;
    return succeeded;
  }

  FileSubscription _requireUpdateSubscription(FileSubscription expected) {
    final current = _subscriptions!.subscriptions
        .where((s) => s.key == expected.key)
        .firstOrNull;
    if (!identical(current, expected)) {
      throw const DownloadException('订阅已变化，请关闭后重新处理更新');
    }
    return current!;
  }

  Future<void> _runUpdate(
    FileSubscription subscription,
    SharedFileMetadata? latest,
    Peer? peer,
    bool chooseLocation,
    bool Function()? isCurrent,
    bool overwrite,
    Future<bool> Function(ReplacementApproval approval, bool locallyModified)?
    confirmOverwrite,
    void Function(bool) result,
  ) async {
    if (_disposed) return;
    final token = TransferCancellation();
    _active = subscription.key;
    _cancellation = token;
    var task = updateTask(subscription);
    FileReplacement? prepared;
    ReplacementApproval? approval;
    try {
      _requireUpdateSubscription(subscription);
      final registration = _subscriptions!.registrationToken(subscription)!;
      if (task == null) _backupPaths.remove(subscription.key);
      if (task == null) {
        if (latest == null ||
            isCurrent?.call() != true ||
            peer == null ||
            peer.terminalId != subscription.sourceTerminalId) {
          throw const DownloadException('来源更新资料已变化，请重新确认');
        }
        _currentPeer(subscription, peer);
        _updateStates[subscription.key] = DownloadState(
          overwrite ? DownloadPhase.confirming : DownloadPhase.choosing,
        );
        _notifyUpdate();
        String? destination;
        if (overwrite) {
          final local = _localCopy(subscription);
          if (local == null) throw const DownloadException('没有可信的本地副本位置，请另存新版');
          approval = await _readReplacement(local.path, token);
          if (_disposed) return;
          final modified =
              approval.content.sizeBytes != local.sizeBytes ||
              approval.content.sha256Hex != local.sha256Hex;
          if (confirmOverwrite == null ||
              !await confirmOverwrite(approval, modified)) {
            _updateStates.remove(subscription.key);
            return;
          }
          token.check();
          if (_disposed) return;
          final newPlan = await _trackReplacement<FileReplacement>(
            _replacements.prepare(approval, token),
          );
          prepared = newPlan;
          destination = newPlan.incoming;
        } else {
          destination = await _picker.choose(latest.name);
        }
        if (_disposed) return;
        if (destination == null) {
          _updateStates.remove(subscription.key);
          return;
        }
        token.check();
        if (isCurrent?.call() != true) {
          throw const DownloadException('来源更新资料已变化，请重新确认');
        }
        task = SubscriptionUpdate(
          previous: subscription,
          file: latest,
          destination: File(destination).absolute.path,
          replacement: prepared,
          taskId: const Uuid().v4(),
        );
      } else if (!task.matches(subscription)) {
        throw const DownloadException('订阅已变化，请取消旧更新任务后重试');
      }
      token.check();
      final replacement = task.replacement;
      if (replacement != null && approval == null) {
        if (chooseLocation) throw const DownloadException('请先取消覆盖任务，再另存新版');
        final content = FileContentVersion(
          sizeBytes: task.file.sizeBytes,
          sha256Hex: task.file.contentSha256!,
        );
        final installed = await _trackReplacement(
          _replacements.installed(replacement, content, token),
        );
        // 中断后的目标缺失交给提交恢复，只恢复旧文件，不继承原覆盖许可。
        final missing =
            replacement.started &&
            await FileSystemEntity.type(
                  replacement.target,
                  followLinks: false,
                ) ==
                FileSystemEntityType.notFound;
        if (installed == null && !missing) {
          _updateStates[task.key] = const DownloadState(
            DownloadPhase.confirming,
          );
          _notifyUpdate();
          approval = await _readReplacement(replacement.target, token);
          if (_disposed) return;
          final baseline = _service.localCopies!.latest(
            subscription.sourceTerminalId,
            subscription.file.shareId,
            subscription.file.version,
          );
          final modified =
              baseline == null ||
              approval.content.sizeBytes != baseline.sizeBytes ||
              approval.content.sha256Hex != baseline.sha256Hex;
          if (confirmOverwrite == null ||
              !await confirmOverwrite(approval, modified)) {
            _updateStates.remove(task.key);
            return;
          }
          token.check();
          if (_disposed) return;
        }
      }
      String? alternateDestination;
      if (chooseLocation &&
          _service
                  .paused(
                    task.downloadKey.$1,
                    task.downloadKey.$2,
                    task.downloadKey.$3,
                  )
                  ?.readyToSave ==
              true) {
        _updateStates[task.key] = const DownloadState(DownloadPhase.choosing);
        _notifyUpdate();
        alternateDestination = await _picker.choose(task.file.name);
        if (_disposed) return;
        if (alternateDestination == null) {
          _updateStates.remove(task.key);
          return;
        }
        token.check();
      }
      // 选择器可以迟到返回；只等待已进入持久化或传输的工作，退出不会被原生对话框阻塞。
      final work = _performUpdate(
        task,
        subscription,
        peer,
        alternateDestination,
        registration,
        approval,
        token,
        result,
      );
      _updateRuns.add(work);
      try {
        await work;
      } finally {
        _updateRuns.remove(work);
      }
    } catch (error) {
      if (!_disposed && token.isCancelled && !token.isPaused) {
        _updateStates.remove(subscription.key);
      } else if (!_disposed) {
        final saved = task == null
            ? null
            : _service.paused(
                task.downloadKey.$1,
                task.downloadKey.$2,
                task.downloadKey.$3,
              );
        _updateStates[subscription.key] = DownloadState(
          token.isPaused ? DownloadPhase.paused : DownloadPhase.failed,
          received: saved?.received ?? 0,
          total: task?.file.sizeBytes ?? 0,
          path: saved?.destination ?? task?.destination,
          error: error is DownloadException
              ? error.message
              : '无法准备新版更新，请检查保存位置后重试',
        );
      }
    } finally {
      if (prepared != null &&
          _updates?.find(subscription.key)?.replacement?.id != prepared.id) {
        await _replacements.discardEmpty(prepared);
      }
      _active = null;
      _cancellation = null;
      if (!_disposed) _notifyUpdate();
    }
  }

  Future<void> _performUpdate(
    SubscriptionUpdate task,
    FileSubscription subscription,
    Peer? peer,
    String? alternateDestination,
    Object registration,
    ReplacementApproval? approval,
    TransferCancellation token,
    void Function(bool) result,
  ) async {
    final key = task.downloadKey;
    try {
      try {
        if (_updates!.find(task.key) == null) {
          // 仅清理已被当前订阅接受的旧意图，不触碰它对应的文件。
          await _updates.add(task);
        } else if (!identical(_updates.find(task.key), task)) {
          final stale = _updates.find(task.key)!;
          if (stale.file.version != subscription.file.version) {
            throw const DownloadException('该文件已有其他更新任务，请先取消');
          }
          await _updates.remove(stale);
          await _updates.add(task);
        }
      } on DownloadException {
        rethrow;
      } catch (_) {
        throw const DownloadException('无法保存新版任务记录，请检查应用数据目录后重试');
      }
      token.check();
      _requireUpdateSubscription(subscription);
      if (alternateDestination != null) {
        task = await _updates.moveDestination(
          task,
          File(alternateDestination).absolute.path,
        );
        token.check();
      }
      final replacement = task.replacement;
      final incoming = FileContentVersion(
        sizeBytes: task.file.sizeBytes,
        sha256Hex: task.file.contentSha256!,
      );
      var receipt = replacement == null
          ? _updateReceipt(task)
          : await _replacements.installed(replacement, incoming, token) ??
                _updateReceipt(task);
      final partial = _service.paused(key.$1, key.$2, key.$3);
      if (receipt == null && partial?.readyToSave == true) {
        _updateStates[task.key] = DownloadState(
          DownloadPhase.saving,
          path: task.destination,
        );
        if (!_disposed) _notifyUpdate();
        receipt = await _service.saveCompleted(
          key.$1,
          key.$2,
          key.$3,
          destination:
              File(partial!.destination).absolute.path == task.destination
              ? null
              : task.destination,
          cancellation: token,
        );
      } else if (receipt == null) {
        if (peer == null || peer.terminalId != subscription.sourceTerminalId) {
          throw const DownloadException('来源当前不可达，请重新发现后继续新版');
        }
        _currentPeer(subscription, peer);
        _updateStates[task.key] = DownloadState(
          DownloadPhase.downloading,
          received: partial?.received ?? 0,
          total: task.file.sizeBytes,
          path: partial?.destination ?? task.destination,
        );
        if (!_disposed) _notifyUpdate();
        receipt = await _downloadWithRetries(
          task.candidate,
          peer,
          token,
          partial?.destination ?? task.destination,
          (received, total) {
            if (_disposed) return;
            _updateStates[task.key] = DownloadState(
              DownloadPhase.downloading,
              received: received,
              total: total,
              path: partial?.destination ?? task.destination,
            );
            _notifyUpdate();
          },
          retryState: (state) => _updateStates[task.key] = state,
          taskId: task.taskId,
          staging: task.replacement != null,
        );
      }
      token.check();
      if (task.replacement != null) {
        _requireUpdateSubscription(subscription);
        if (!identical(
          _subscriptions!.registrationToken(subscription),
          registration,
        )) {
          throw const DownloadException('订阅已变化，未覆盖原文件');
        }
        if (approval != null) {
          task = await _updates.beginReplacement(task, approval);
          token.check();
        }
        // 每次调用都会先识别已提交结果；有备份的成功覆盖不会因登记重试被执行第二次。
        try {
          receipt = await _replacements.replace(
            task.replacement!,
            incoming,
            approval,
            token,
            checkCurrent: () {
              _requireUpdateSubscription(subscription);
              if (!identical(
                _subscriptions.registrationToken(subscription),
                registration,
              )) {
                throw const DownloadException('订阅已变化，未覆盖原文件');
              }
            },
          );
        } finally {
          // 覆盖或恢复可能改变旧路径，之前显示的本地检查结论不能继续沿用。
          final oldCopy = _service.localCopies!.latest(
            subscription.sourceTerminalId,
            subscription.file.shareId,
            subscription.file.version,
          );
          if (oldCopy != null) _copyStates.remove(oldCopy);
        }
        _backupPaths[task.key] = task.replacement!.backup;
        token.check();
      }
      // 登记失败后的重试不联网，但必须重新读取已提交文件，不能只相信历史完成标记。
      if (receipt.sizeBytes != task.file.sizeBytes ||
          receipt.sha256Hex != task.file.contentSha256) {
        throw const DownloadException('新版校验记录与已确认版本不符，请取消更新后重新另存');
      }
      final copy = LocalCopy(
        terminalId: key.$1,
        shareId: key.$2,
        version: key.$3,
        path: File(receipt.path).absolute.path,
        sizeBytes: task.file.sizeBytes,
        sha256Hex: task.file.contentSha256!,
      );
      final check = SourceInspectionCancellation();
      final unregister = token.listen(check.cancel);
      LocalCopyStatus status;
      try {
        status = await _copyInspector.check(copy, check);
      } finally {
        unregister();
      }
      token.check();
      if (status != LocalCopyStatus.unchanged) {
        throw const DownloadException('新版文件已变化或无法读取，旧订阅保持不变，请取消更新后重新另存');
      }
      try {
        await _service.localCopies!.record(key, receipt);
      } catch (_) {
        throw const DownloadException('新版已保存，但校验基线记录失败，可重试登记');
      }
      token.check();
      if (task.replacement != null) {
        await _service.acceptReplacementReceipt(
          key,
          receipt,
          taskId: task.taskId,
        );
        token.check();
      }
      _updateStates[task.key] = DownloadState(
        DownloadPhase.saving,
        received: receipt.sizeBytes,
        total: receipt.sizeBytes,
        path: receipt.path,
      );
      if (!_disposed) _notifyUpdate();
      try {
        await _subscriptions!.acceptUpdate(
          subscription,
          task.file,
          registration: registration,
        );
      } on DownloadException {
        rethrow;
      } catch (_) {
        throw const DownloadException('新版已保存，但订阅登记失败，可重试登记');
      }
      // 登记持久化成功后即以成功为准，稍后发生的取消不能回滚或删除已保存文件。
      _versions[task.key] = task.file.version;
      _states[task.key] = DownloadState(
        DownloadPhase.completed,
        received: receipt.sizeBytes,
        total: receipt.sizeBytes,
        path: receipt.path,
      );
      _updateStates.remove(task.key);
      try {
        await _updates.remove(task);
      } catch (_) {
        _states[task.key] = DownloadState(
          DownloadPhase.completed,
          received: receipt.sizeBytes,
          total: receipt.sizeBytes,
          path: receipt.path,
          error: '新版已保存并登记，但旧更新记录清理失败',
        );
      }
      result(true);
    } catch (error) {
      if (token.isCancelled && !token.isPaused) {
        try {
          await _service.discard(key.$1, key.$2, key.$3);
          await _updates!.remove(task);
          if (task.replacement != null) {
            await _replacements.discardEmpty(task.replacement!);
          }
          _updateStates.remove(task.key);
        } catch (_) {
          if (!_disposed) {
            _updateStates[task.key] = const DownloadState(
              DownloadPhase.failed,
              error: '取消新版任务失败，请重试',
            );
          }
        }
      } else if (!_disposed) {
        final partial = _service.paused(key.$1, key.$2, key.$3);
        final receipt = _updateReceipt(task);
        _updateStates[task.key] = DownloadState(
          receipt != null
              ? DownloadPhase.completed
              : partial?.readyToSave == true
              ? DownloadPhase.awaitingSave
              : token.isPaused || partial != null
              ? DownloadPhase.paused
              : DownloadPhase.failed,
          received: receipt?.sizeBytes ?? partial?.received ?? 0,
          total: task.file.sizeBytes,
          path: receipt?.path ?? partial?.destination ?? task.destination,
          error: token.isPaused
              ? null
              : error is DownloadException
              ? error.message
              : peer?.platform == PeerPlatform.ios ||
                    peer?.platform == PeerPlatform.ipados
              ? '下载已中断，请让 iOS 提供方将应用切换到前台，并保持到下载完成'
              : '无法完成新版更新，请检查网络或保存位置后重试',
        );
      }
    }
  }

  void pauseUpdate(FileSubscription subscription) {
    if (_disposed || !hasPendingUpdate(subscription)) return;
    _queue.remove(subscription.key);
    if (_active == subscription.key) _cancellation?.pause();
    _notifyUpdate();
  }

  Future<void> cancelUpdate(FileSubscription subscription) async {
    if (_disposed || !hasPendingUpdate(subscription)) return;
    _queue.remove(subscription.key);
    if (_active == subscription.key) {
      _cancellation?.cancel();
      return;
    }
    final work = _discardUpdate(subscription);
    _updateRuns.add(work);
    try {
      await work;
    } finally {
      _updateRuns.remove(work);
    }
  }

  Future<void> _discardUpdate(FileSubscription subscription) async {
    final task = updateTask(subscription);
    try {
      if (task != null) {
        final key = task.downloadKey;
        await _service.discard(key.$1, key.$2, key.$3);
        await _updates!.remove(task);
        if (task.replacement != null) {
          await _replacements.discardEmpty(task.replacement!);
        }
      }
      _updateStates.remove(subscription.key);
    } catch (_) {
      _updateStates[subscription.key] = const DownloadState(
        DownloadPhase.failed,
        error: '取消新版任务失败，请重试',
      );
    }
    if (!_disposed) _notifyUpdate();
  }
}
