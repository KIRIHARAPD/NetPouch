import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../models/peer.dart';
import '../models/peer_address.dart';
import '../ports/download_target.dart';
import '../ports/download_checkpoints_store.dart';
import '../protocol/shared_catalog.dart';
import '../protocol/shared_catalog_client.dart';
import 'byte_range.dart';
import 'download_models.dart';
import 'download_checkpoint.dart';
import 'checkpoint_digest.dart';
import 'download_storage_error.dart';
import '../ports/download_disk_space.dart';
import 'local_copies_repository.dart';
import 'transfer_history_repository.dart';
import '../models/transfer_record.dart';
import '../models/terminal_identity.dart';

class _DownloadDigest implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// 已刷新到临时文件的断点；恢复失败时保留记录供用户重试或取消。
/// 前缀摘要证明本地内容未被改变，不代替最终的来源整文件摘要校验。
class PausedDownload {
  PausedDownload._(
    this.destination,
    this.received,
    this.total,
    this.sha256Hex,
    this.prefixSha256,
    this._target, {
    this.prefixAlgorithm = 'sha256',
    this.readyToSave = false,
  });
  final String destination;
  final int received;
  final int total;
  final String sha256Hex;
  final String prefixSha256;
  final ResumableDownloadTarget? _target;
  String? recoveryError;
  final String prefixAlgorithm;
  final bool readyToSave;
}

/// 单连接顺序续传：每次连接前重读清单，恢复前校验本地前缀，最后核对完整文件。
/// 配置持久存储后暂停及正常退出保留断点，重启只恢复状态，不自动请求网络。
class FileDownloadService {
  FileDownloadService({
    required this.targets,
    this.checkpoints,
    this.localCopies,
    this.history,
    SharedCatalogClient? catalogClient,
    this.idleTimeout = const Duration(seconds: 15),
    this.checkpointBytes = 8 * 1024 * 1024,
    this.checkpointInterval = const Duration(seconds: 2),
  }) : _catalogClient = catalogClient ?? SharedCatalogClient() {
    if (checkpointBytes <= 0 || checkpointInterval <= Duration.zero) {
      throw ArgumentError('检查点间隔必须大于零');
    }
  }
  final DownloadTargetFactory targets;
  final DownloadCheckpointsStore? checkpoints;
  final LocalCopiesRepository? localCopies;
  final TransferHistoryRepository? history;
  final _taskIds = <(String, String, String), String>{};
  final _staging = <(String, String, String)>{};
  final _fileNames = <(String, String, String), String>{};
  final SharedCatalogClient _catalogClient;
  final Duration idleTimeout;
  final int checkpointBytes;
  final Duration checkpointInterval;
  final _paused = <(String, String, String), PausedDownload>{};
  TransferCancellation? _activeCancellation;
  Completer<void>? _done;
  bool _closed = false;
  bool _restored = false;
  Future<void>? _restoring;
  Future<void>? _closing;
  Future<void> _saving = Future.value();
  final _records = <(String, String, String), DownloadCheckpoint>{};
  final _completed = <(String, String, String), DownloadReceipt>{};
  String? persistenceWarning;

  /// 继续或人工重试沿用任务；一次已保存的下载再次发起时重新分配。
  String? taskIdFor(String terminalId, String shareId, String version) {
    final key = (terminalId, shareId, version);
    return _completed.containsKey(key) && !_paused.containsKey(key)
        ? null
        : _taskIds[key];
  }

  HistoryOperation? _localHistory(
    (String, String, String) key,
    String path,
    int size,
    TransferActivity activity,
  ) => history?.start(
    taskId: _taskIds[key] ??= const Uuid().v4(),
    providerId: key.$1,
    requesterId: history!.localTerminalId,
    shareId: key.$2,
    version: key.$3,
    name: _fileNames[key] ?? File(path).uri.pathSegments.last,
    fileSize: size,
    direction: TransferDirection.incoming,
    activity: activity,
    localPath: File(path).absolute.path,
  );

  Future<void> _commit(
    DownloadTarget target,
    (String, String, String) key,
    String path,
    int size,
    TransferCancellation token, {
    HistoryOperation? action,
  }) async {
    action ??= _localHistory(
      key,
      path,
      size,
      _staging.contains(key) ? TransferActivity.stage : TransferActivity.save,
    );
    try {
      await target.commit(checkCancelled: token.check);
      action?.finish(TransferResult.saved);
    } catch (_) {
      action?.finish(
        token.isPaused
            ? TransferResult.paused
            : token.isCancelled
            ? TransferResult.cancelled
            : TransferResult.failed,
        failure: TransferFailure.storage,
      );
      rethrow;
    }
  }

  void _recoveredHistory(
    (String, String, String) key,
    DownloadReceipt receipt,
    TransferActivity activity,
  ) {
    final logger = history;
    if (logger == null) return;
    logger.note(
      taskId: _taskIds[key] ??= const Uuid().v4(),
      providerId: key.$1,
      shareId: key.$2,
      version: key.$3,
      name: _fileNames[key] ?? File(receipt.path).uri.pathSegments.last,
      fileSize: receipt.sizeBytes,
      activity: activity,
      result: activity == TransferActivity.relocate
          ? TransferResult.saved
          : TransferResult.recovered,
      localPath: File(receipt.path).absolute.path,
    );
  }

  Future<void> _checkCapacity(String destination, int additionalBytes) async {
    final guard = targets;
    if (guard is DownloadCapacityGuard) {
      await (guard as DownloadCapacityGuard).ensureCapacity(
        destination,
        additionalBytes,
      );
    }
  }

  /// 写入或读取故障不删除已确认的断点。重开时只采用已核验偏移，并丢弃失败写入的尾部。
  Future<void> _retainStorageFailure(
    (String, String, String) key,
    ResumableDownloadTarget target,
    SharedFileMetadata current,
    String destination,
    int received,
    String prefix,
    DownloadStorageException error,
  ) async {
    try {
      await target.suspend();
    } catch (_) {
      // 平台适配器保证刷新失败仍关闭句柄；后续读取判断已确认前缀是否还可使用。
    }
    var record = _records[key];
    if (record == null && target is PersistentDownloadTarget) {
      record = DownloadCheckpoint(
        terminalId: key.$1,
        shareId: key.$2,
        version: key.$3,
        destination: File(destination).absolute.path,
        received: received,
        total: current.sizeBytes,
        sha256Hex: current.contentSha256!,
        prefixSha256: prefix,
        temporaryId: target.temporaryId,
        parentPath: target.parentPath,
        prefixAlgorithm: CheckpointDigest.algorithm,
        taskId: _taskIds[key],
        staging: _staging.contains(key),
      );
    }
    if (record == null) {
      // 不具备恢复能力的目标不能冒充有效断点，也不报告成功。
      await target.abort();
      return;
    }
    PersistentDownloadTarget? restored;
    try {
      final factory = targets;
      if (factory is PersistentDownloadTargetFactory) {
        restored = await factory.restore(record);
      }
    } catch (_) {
      // 磁盘已拔出或权限仍未恢复时只保留记录，不继续操作其路径。
    }
    _paused[key] = PausedDownload._(
      record.destination,
      record.received,
      record.total,
      record.sha256Hex,
      record.prefixSha256,
      restored,
      prefixAlgorithm: record.prefixAlgorithm,
      readyToSave: record.readyToSave,
    )..recoveryError = error.message;
    // 已有持久记录无需重写，磁盘满时也不会因为再次保存失败而撤销它。
    if (checkpoints != null && !_records.containsKey(key) && restored != null) {
      try {
        await _persistPaused(key, _paused[key]!);
      } catch (_) {
        _paused[key]!.recoveryError = '${error.message}；进度尚未保存，请勿退出';
      }
    }
  }

  DownloadReceipt? recovered(
    String terminalId,
    String shareId,
    String version,
  ) =>
      _completed[(terminalId, shareId, version)] ??
      localCopies?.latest(terminalId, shareId, version)?.receipt;

  /// 覆盖服务已核验新版迁至原路径后，把完整恢复记录收束到最终位置。
  /// 只撤销检查点、不删除任何路径，避免重启仍把已移走的接收副本显示为保存失败。
  Future<void> acceptReplacementReceipt(
    (String, String, String) key,
    DownloadReceipt receipt, {
    String? taskId,
  }) async {
    if (_done != null) throw const DownloadException('已有接收任务正在进行');
    final checkpoint = _records[key];
    final known =
        _completed[key] ?? localCopies?.latest(key.$1, key.$2, key.$3)?.receipt;
    if (known == null ||
        known.sizeBytes != receipt.sizeBytes ||
        known.sha256Hex != receipt.sha256Hex ||
        (checkpoint != null &&
            (!checkpoint.readyToSave ||
                checkpoint.total != receipt.sizeBytes ||
                checkpoint.sha256Hex != receipt.sha256Hex))) {
      throw const DownloadException('覆盖结果与已校验接收记录不符，请保留文件并重新检查');
    }
    if (checkpoint != null) {
      try {
        await _changeRecords((records) => records.remove(key));
      } catch (_) {
        throw const DownloadException('新版已覆盖，但接收恢复记录清理失败，可重试完成更新');
      }
    }
    _paused.remove(key);
    _completed[key] = receipt;
    _taskIds.putIfAbsent(key, () => taskId ?? const Uuid().v4());
    _recoveredHistory(key, receipt, TransferActivity.relocate);
    _staging.remove(key);
  }

  /// 文件提交成功后先保存基线再删除完整断点；失败仍报告保存成功，保留断点供重启补记。
  Future<DownloadReceipt> _finish(
    (String, String, String) key,
    DownloadReceipt receipt, {
    bool recovered = false,
  }) async {
    _completed[key] = receipt;
    if (recovered) _recoveredHistory(key, receipt, TransferActivity.recovery);
    persistenceWarning = null;
    try {
      await localCopies?.record(key, receipt);
    } catch (_) {
      persistenceWarning = '文件已保存，但本地校验基线保存失败，请重启后重试';
      return receipt;
    }
    if (checkpoints != null && _records.containsKey(key)) {
      try {
        await _changeRecords((records) => records.remove(key));
      } catch (_) {
        persistenceWarning = '文件已保存，但旧下载记录清理失败';
      }
    }
    return receipt;
  }

  /// 串行保存完整快照；保存失败不发布新记录，后续操作仍可重试。
  Future<void> _changeRecords(
    void Function(Map<(String, String, String), DownloadCheckpoint>) change,
  ) {
    final operation = _saving.then((_) async {
      final next = Map<(String, String, String), DownloadCheckpoint>.of(
        _records,
      );
      change(next);
      await checkpoints?.save(next.values.toList());
      _records
        ..clear()
        ..addAll(next);
    });
    _saving = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return operation;
  }

  Future<void> restore() => _restoring ??= _restore();
  Future<void> _restore() async {
    if (_restored) return;
    final records = await checkpoints?.load() ?? <DownloadCheckpoint>[];
    if (checkpoints != null && targets is! PersistentDownloadTargetFactory) {
      throw const DownloadException('当前保存适配器不支持恢复下载');
    }
    _records.addEntries(records.map((r) => MapEntry(r.key, r)));
    for (final record in records) {
      _taskIds[record.key] = record.taskId ?? const Uuid().v4();
      if (record.staging) _staging.add(record.key);
      PersistentDownloadTarget? target;
      String? error;
      try {
        target = await (targets as PersistentDownloadTargetFactory).restore(
          record,
        );
        if (target == null) {
          await _finish(
            record.key,
            DownloadReceipt(
              path: record.destination,
              sizeBytes: record.total,
              sha256Hex: record.sha256Hex,
            ),
            recovered: true,
          );
          continue;
        }
      } catch (failure) {
        error = failure is DownloadException
            ? failure.message
            : '无法读取下载临时文件，请检查保存目录后重试';
      }
      _paused[record.key] = PausedDownload._(
        record.destination,
        record.received,
        record.total,
        record.sha256Hex,
        record.prefixSha256,
        target,
        prefixAlgorithm: record.prefixAlgorithm,
        readyToSave: record.readyToSave,
      )..recoveryError = error;
    }
    _restored = true;
  }

  Future<void> _persistPaused(
    (String, String, String) key,
    PausedDownload partial,
  ) async {
    if (checkpoints == null) return;
    final target = partial._target;
    if (target is! PersistentDownloadTarget) {
      throw const DownloadException('当前保存适配器不支持持久下载');
    }
    final record = DownloadCheckpoint(
      terminalId: key.$1,
      shareId: key.$2,
      version: key.$3,
      destination: File(partial.destination).absolute.path,
      received: partial.received,
      total: partial.total,
      sha256Hex: partial.sha256Hex,
      prefixSha256: partial.prefixSha256,
      temporaryId: target.temporaryId,
      parentPath: target.parentPath,
      prefixAlgorithm: partial.prefixAlgorithm,
      readyToSave: partial.readyToSave,
      taskId: _taskIds[key],
      staging: _staging.contains(key),
    );
    await _changeRecords((records) => records[key] = record);
  }

  PausedDownload? paused(String terminalId, String shareId, String version) =>
      _paused[(terminalId, shareId, version)];
  Future<void> discard(
    String terminalId,
    String shareId,
    String version,
  ) async {
    final key = (terminalId, shareId, version);
    final taskId = _taskIds[key];
    final logger = history;
    void noteCancellation() {
      if (taskId != null && logger != null) {
        logger.note(
          taskId: taskId,
          providerId: terminalId,
          shareId: shareId,
          version: version,
          name: _fileNames[key] ?? '接收文件',
          fileSize:
              _paused[key]?.total ??
              _records[key]?.total ??
              _completed[key]?.sizeBytes ??
              0,
          activity: TransferActivity.cancel,
          result: TransferResult.cancelled,
        );
      }
    }

    final previous = _paused[key];
    if (previous == null) {
      // 已提交但基线或清理失败时仍可能有完整检查点。取消只撤销此记录，不删除最终文件。
      if (_completed.containsKey(key) && _records.containsKey(key)) {
        await _changeRecords((records) => records.remove(key));
      }
      noteCancellation();
      _taskIds.remove(key);
      _staging.remove(key);
      return;
    }
    // 先撤销恢复记录，再清理确认归属的文件；损坏或失联的路径不参与删除。
    if (checkpoints != null) {
      await _changeRecords((records) => records.remove(key));
    }
    await previous._target?.abort();
    if (identical(_paused[key], previous)) _paused.remove(key);
    noteCancellation();
    _taskIds.remove(key);
    _staging.remove(key);
  }

  Stream<List<int>> _stored(
    ResumableDownloadTarget target,
    int length,
    TransferCancellation token,
  ) async* {
    var read = 0;
    await for (final bytes in target.readPartial()) {
      token.check();
      if (bytes.length > length - read) {
        throw const DownloadException('续传临时文件长度已改变');
      }
      read += bytes.length;
      yield bytes;
    }
    token.check();
    if (read != length) throw const DownloadException('续传临时文件长度已改变');
  }

  Future<DownloadReceipt> download(
    Peer peer,
    SharedFileMetadata expected, {
    required String destination,
    bool resume = false,
    TransferCancellation? cancellation,
    void Function(int received, int total)? onProgress,
    String? taskId,
    bool staging = false,
  }) async {
    if (_closed) throw const DownloadException('下载服务已关闭');
    if (checkpoints != null && !_restored) {
      throw const DownloadException('下载检查点尚未恢复');
    }
    if (_done != null) throw const DownloadException('已有下载正在进行');
    final key = (peer.terminalId, expected.shareId, expected.version);
    final previous = _paused[key];
    if (resume && previous == null) throw const DownloadException('没有可继续的下载进度');
    if (!resume && previous != null) {
      throw const DownloadException('请先继续或取消已有下载进度');
    }
    if (previous != null && previous.destination != destination) {
      throw const DownloadException('续传保存位置不匹配');
    }
    if (!resume && _paused.length >= 8) {
      throw const DownloadException('已暂停任务过多，请先继续或取消');
    }
    if (taskId != null && !TerminalIdentity.isValidId(taskId)) {
      throw const DownloadException('传输任务标识无效');
    }
    final operationId = resume
        ? _taskIds[key] ?? taskId ?? const Uuid().v4()
        : taskId ?? const Uuid().v4();
    _taskIds[key] = operationId;
    _fileNames[key] = expected.name;
    if (staging) {
      _staging.add(key);
    } else if (!resume) {
      _staging.remove(key);
    }
    final attemptId = const Uuid().v4();
    final offset = previous?.received ?? 0;
    final record = history?.start(
      taskId: operationId,
      providerId: peer.terminalId,
      requesterId: history!.localTerminalId,
      shareId: expected.shareId,
      version: expected.version,
      name: expected.name,
      fileSize: expected.sizeBytes,
      direction: TransferDirection.incoming,
      attemptId: attemptId,
      rangeRequested: offset > 0,
      rangeStart: offset < expected.sizeBytes ? offset : null,
      rangeEnd: offset < expected.sizeBytes ? expected.sizeBytes - 1 : null,
    );
    final token = cancellation ?? TransferCancellation();
    final done = Completer<void>();
    _done = done;
    _activeCancellation = token;
    DownloadTarget? target;
    HttpClient? client;
    void Function()? unregister;
    SharedFileMetadata? current;
    var received = previous?.received ?? 0;
    var committed = false;
    var prefixReady = previous == null;
    var hashClosed = false;
    var checkpointFailed = false;
    var verified = false;
    var contentVerified = false;
    HistoryOperation? saveAction;
    var savedOffset = received;
    final checkpointClock = Stopwatch()..start();
    final checkpointHash = CheckpointDigest();
    final result = _DownloadDigest();
    final hash = sha256.startChunkedConversion(result);
    Object? failure;
    Future<void> saveProgress({bool readyToSave = false}) async {
      if (checkpoints == null) return;
      final persistent = target;
      final metadata = current;
      if (persistent is! PersistentDownloadTarget || metadata == null) {
        throw const DownloadException('当前保存适配器不支持持久下载');
      }
      try {
        // 数据先刷新，再保存偏移；期间串行等待，检查点不会落后于另一条并发写入。
        await persistent.flush();
        await _persistPaused(
          key,
          PausedDownload._(
            destination,
            received,
            metadata.sizeBytes,
            metadata.contentSha256!,
            checkpointHash.snapshot,
            persistent,
            prefixAlgorithm: CheckpointDigest.algorithm,
            readyToSave: readyToSave,
          ),
        );
        savedOffset = received;
        checkpointClock.reset();
      } catch (error) {
        checkpointFailed = true;
        if (error is DownloadStorageException) rethrow;
        throw const DownloadException('下载进度保存失败，已暂停接收，请检查保存位置后继续');
      }
    }

    try {
      token.check();
      PeerAddress? address;
      SharedCatalog? catalog;
      Object? lastError;
      for (final candidate in peer.addresses.take(8)) {
        try {
          catalog = await _catalogClient.fetch(
            candidate,
            expectedTerminalId: peer.terminalId,
            cancellation: token,
          );
          address = candidate;
          break;
        } catch (error) {
          token.check();
          lastError = error;
        }
      }
      token.check();
      if (catalog == null || address == null) {
        if (lastError is SocketException ||
            lastError is TimeoutException ||
            lastError is HttpException) {
          throw lastError!;
        }
        throw const DownloadException('无法读取来源清单，请刷新后重试');
      }
      for (final file in catalog.files) {
        if (file.shareId == expected.shareId) {
          current = file;
          break;
        }
      }
      if (current == null) throw const DownloadException('来源已停止共享此文件');
      if (!current.available || current.contentSha256 == null) {
        throw const DownloadException('源文件暂不可用或未提供内容校验，请重新检查来源');
      }
      if (current.version != expected.version ||
          current.sizeBytes != expected.sizeBytes ||
          (expected.contentSha256 != null &&
              current.contentSha256 != expected.contentSha256) ||
          (previous != null &&
              (previous.total != current.sizeBytes ||
                  previous.sha256Hex != current.contentSha256))) {
        throw const DownloadException('来源文件有更新，请重新确认订阅版本后下载');
      }
      await _checkCapacity(destination, current.sizeBytes - received);
      token.check();
      if (previous == null) {
        target = await targets.create(destination);
      } else {
        target = previous._target;
        if (target == null) {
          final record = _records[key];
          if (record == null || targets is! PersistentDownloadTargetFactory) {
            throw const DownloadException('下载检查点不可用');
          }
          target = await (targets as PersistentDownloadTargetFactory).restore(
            record,
          );
          if (target == null) {
            _paused.remove(key);
            return await _finish(
              key,
              DownloadReceipt(
                path: destination,
                sizeBytes: current.sizeBytes,
                sha256Hex: current.contentSha256!,
              ),
              recovered: true,
            );
          }
        }
        _paused.remove(key);
        final prefix = _DownloadDigest();
        final prefixHash = sha256.startChunkedConversion(prefix);
        await for (final bytes in _stored(
          target as ResumableDownloadTarget,
          previous.received,
          token,
        )) {
          hash.add(bytes);
          prefixHash.add(bytes);
          checkpointHash.add(bytes);
        }
        prefixHash.close();
        final prefixDigest =
            previous.prefixAlgorithm == CheckpointDigest.algorithm
            ? checkpointHash.snapshot
            : prefix.value.toString();
        if (prefixDigest != previous.prefixSha256) {
          throw const DownloadException('续传临时文件内容已改变，请重新下载');
        }
        prefixReady = true;
        await target.reopen(previous.received);
      }
      token.check();
      // 首次内容请求前也建立零偏移记录；恢复旧检查点时在同一偏移升级摘要格式。
      await saveProgress();
      onProgress?.call(received, current.sizeBytes);
      // 已写满但尚未提交的断点不请求无效的 bytes=总长度-，直接重新校验并提交。
      if (received < current.sizeBytes || current.sizeBytes == 0) {
        final start = received;
        client = HttpClient()..findProxy = (_) => 'DIRECT';
        client.autoUncompress = false;
        client.connectionTimeout = idleTimeout;
        final connection = client;
        if (record != null) record.requestIssued = true;
        unregister = token.listen(() => connection.close(force: true));
        final request = await client
            .getUrl(
              Uri(
                scheme: 'http',
                host: address.host,
                port: address.port,
                path: '/v1/shares/${current.shareId}/content',
              ),
            )
            .timeout(idleTimeout);
        request.followRedirects = false;
        request.headers.set(FileTransferProtocol.taskHeader, operationId);
        request.headers.set(FileTransferProtocol.attemptHeader, attemptId);
        if (history != null) {
          request.headers.set(
            FileTransferProtocol.requesterHeader,
            history!.localTerminalId,
          );
        }
        request.headers.set(
          FileTransferProtocol.terminalHeader,
          peer.terminalId,
        );
        request.headers.set(
          FileTransferProtocol.versionHeader,
          current.version,
        );
        request.headers.set(
          HttpHeaders.ifMatchHeader,
          FileTransferProtocol.etag(current.contentSha256!),
        );
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        if (start > 0) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-');
        }
        final response = await request.close().timeout(idleTimeout);
        if (record != null) record.httpStatus = response.statusCode;
        token.check();
        if (response.statusCode !=
            (start > 0 ? HttpStatus.partialContent : HttpStatus.ok)) {
          throw DownloadException(
            start > 0 && response.statusCode == HttpStatus.ok
                ? '来源未返回续传区段，已拒绝追加完整响应'
                : response.statusCode == HttpStatus.preconditionFailed
                ? '来源文件版本已改变，请刷新后重试'
                : response.statusCode == HttpStatus.notFound
                ? '来源已停止共享此文件，请刷新来源清单'
                : response.statusCode == HttpStatus.serviceUnavailable
                ? '来源暂不可用或正在处理其他传输，请稍后重试'
                : response.statusCode == HttpStatus.conflict
                ? '来源终端身份不匹配，请重新发现后重试'
                : response.statusCode == HttpStatus.requestedRangeNotSatisfiable
                ? '来源无法提供所需区段，请刷新文件版本后重试'
                : '下载请求失败：HTTP 状态码为 ${response.statusCode}',
          );
        }
        final encoding = response.headers.value(
          HttpHeaders.contentEncodingHeader,
        );
        final range = response.headers.value(HttpHeaders.contentRangeHeader);
        final expectedRange = start > 0
            ? ByteRange(
                start,
                current.sizeBytes - 1,
                current.sizeBytes,
              ).contentRange
            : null;
        if (range != expectedRange ||
            response.headers.contentType?.mimeType !=
                'application/octet-stream' ||
            (encoding != null && encoding != 'identity') ||
            response.headers.value(FileTransferProtocol.terminalHeader) !=
                peer.terminalId ||
            response.headers.value(FileTransferProtocol.versionHeader) !=
                current.version ||
            response.headers.value(HttpHeaders.etagHeader) !=
                FileTransferProtocol.etag(current.contentSha256!) ||
            response.headers.value(FileTransferProtocol.sizeHeader) !=
                current.sizeBytes.toString() ||
            (response.contentLength >= 0 &&
                response.contentLength != current.sizeBytes - start)) {
          throw const DownloadException('下载响应的身份、版本、区段或长度不匹配');
        }
        await for (final bytes in response.timeout(idleTimeout)) {
          if (record != null) record.observedBytes += bytes.length;
          token.check();
          if (bytes.length > current.sizeBytes - received) {
            throw const DownloadException('下载内容超过声明大小');
          }
          await target.write(bytes);
          hash.add(bytes);
          checkpointHash.add(bytes);
          received += bytes.length;
          if (checkpoints != null &&
              (received - savedOffset >= checkpointBytes ||
                  checkpointClock.elapsed >= checkpointInterval)) {
            await saveProgress();
          }
          onProgress?.call(received, current.sizeBytes);
        }
      }
      token.check();
      hash.close();
      hashClosed = true;
      if (received != current.sizeBytes ||
          result.value.toString() != current.contentSha256) {
        throw const DownloadException('下载内容校验失败，请重新下载');
      }
      if (target is ResumableDownloadTarget) {
        await target.suspend();
        // 提交前再读取实际临时文件，避免只验证内存中接收过的字节而遗漏磁盘改动。
        final storedHash = await sha256
            .bind(_stored(target, received, token))
            .single;
        if (storedHash.toString() != current.contentSha256) {
          throw const DownloadException('临时文件内容校验失败，请重新下载');
        }
        // 先保存完整断点再提交；崩溃后可识别“已提交但记录尚未删除”的情况。
        verified = true;
        contentVerified = true;
        saveAction = _localHistory(
          key,
          destination,
          received,
          _staging.contains(key)
              ? TransferActivity.stage
              : TransferActivity.save,
        );
        await saveProgress(readyToSave: true);
      }
      contentVerified = true;
      await _commit(
        target,
        key,
        destination,
        received,
        token,
        action: saveAction,
      );
      committed = true;
      return await _finish(
        key,
        DownloadReceipt(
          path: destination,
          sizeBytes: received,
          sha256Hex: current.contentSha256!,
        ),
      );
    } catch (error) {
      failure = error;
      token.check();
      rethrow;
    } finally {
      unregister?.call();
      client?.close(force: true);
      try {
        if (!committed && target != null) {
          if (failure is DownloadStorageException &&
              failure.stage != DownloadStorageStage.checkpoint &&
              !verified &&
              !(!token.isPaused && token.isCancelled) &&
              target is ResumableDownloadTarget &&
              current != null) {
            await _retainStorageFailure(
              key,
              target,
              current,
              destination,
              received,
              checkpointHash.snapshot,
              failure,
            );
            // 校验旧前缀期间仍可能收到取消请求，不能把已取消任务重新留在暂停列表。
            if (token.isCancelled && !token.isPaused) {
              await discard(key.$1, key.$2, key.$3);
              token.check();
            }
          } else {
            final network =
                failure is SocketException ||
                failure is HttpException ||
                failure is TimeoutException;
            final unchangedPrefix =
                previous != null &&
                prefixReady &&
                received == previous.received;
            final retain =
                (!_closed || checkpoints != null) &&
                !(!token.isPaused && token.isCancelled) &&
                (token.isPaused ||
                    verified ||
                    checkpointFailed ||
                    (prefixReady && network && received > 0) ||
                    unchangedPrefix);
            if (retain &&
                target is ResumableDownloadTarget &&
                current != null) {
              try {
                await target.suspend();
                if (await target.length() != received) {
                  throw const DownloadException('续传临时文件长度已改变');
                }
                if (!prefixReady && previous != null) {
                  _paused[key] = previous;
                } else {
                  if (!hashClosed) {
                    hash.close();
                    hashClosed = true;
                  }
                  final partial = PausedDownload._(
                    destination,
                    received,
                    current.sizeBytes,
                    current.contentSha256!,
                    checkpointHash.snapshot,
                    target,
                    prefixAlgorithm: CheckpointDigest.algorithm,
                    readyToSave: verified,
                  );
                  if (verified && !token.isCancelled) {
                    partial.recoveryError = failure is DownloadStorageException
                        ? '${failure.message}；文件已接收，可重试保存或另存'
                        : '文件已接收，但保存失败，可重试保存或另存';
                  }
                  _paused[key] = partial;
                  try {
                    await _persistPaused(key, partial);
                  } catch (error) {
                    partial.recoveryError = error is DownloadStorageException
                        ? '${error.message}；本次运行仍可继续，请勿退出'
                        : '下载进度保存失败，本次运行仍可继续，请勿退出';
                    throw DownloadException(partial.recoveryError!);
                  }
                }
              } catch (_) {
                // 保存检查点失败时仍保留本次运行内的进度，不能顺手删除旧记录引用的文件。
                if (!_paused.containsKey(key)) await target.abort();
                rethrow;
              }
            } else {
              if (checkpoints != null && _records.containsKey(key)) {
                await _changeRecords((records) => records.remove(key));
              }
              await target.abort();
            }
          }
        }
      } finally {
        final outcome = contentVerified && record?.requestIssued == true
            ? TransferResult.received
            : token.isPaused
            ? TransferResult.paused
            : token.isCancelled
            ? TransferResult.cancelled
            : failure == null
            ? TransferResult.skipped
            : TransferResult.failed;
        record?.finish(
          outcome,
          failure: outcome != TransferResult.failed
              ? null
              : failure is DownloadStorageException
              ? TransferFailure.storage
              : failure is SocketException ||
                    failure is HttpException ||
                    failure is TimeoutException
              ? TransferFailure.network
              : TransferFailure.protocol,
        );
        saveAction?.finish(
          token.isPaused
              ? TransferResult.paused
              : token.isCancelled
              ? TransferResult.cancelled
              : TransferResult.failed,
          failure: TransferFailure.storage,
        );
        _activeCancellation = null;
        _done = null;
        done.complete();
      }
    }
  }

  /// 已校验内容的本地保存，不读取来源清单，也不要求来源仍在线。
  /// 另存通过新目录内的临时文件迁移，先持久化新引用再释放旧内容，可跨磁盘使用。
  Future<DownloadReceipt> saveCompleted(
    String terminalId,
    String shareId,
    String version, {
    String? destination,
    TransferCancellation? cancellation,
  }) async {
    if (_closed) throw const DownloadException('下载服务已关闭');
    if (_done != null) throw const DownloadException('已有任务正在进行');
    final key = (terminalId, shareId, version);
    var partial = _paused[key];
    if (partial == null || !partial.readyToSave) {
      throw const DownloadException('文件尚未完成校验，不能直接保存');
    }
    final token = cancellation ?? TransferCancellation();
    final done = Completer<void>();
    _done = done;
    _activeCancellation = token;
    DownloadTarget? pending;
    var foundSaved = false;
    final action = _localHistory(
      key,
      destination ?? partial.destination,
      partial.total,
      _staging.contains(key) ? TransferActivity.stage : TransferActivity.save,
    );
    try {
      token.check();
      var target = partial._target;
      if (target == null) {
        final record = _records[key];
        if (record == null || targets is! PersistentDownloadTargetFactory) {
          throw const DownloadException('下载检查点不可用');
        }
        target = await (targets as PersistentDownloadTargetFactory).restore(
          record,
        );
        if (target == null) {
          _paused.remove(key);
          foundSaved = true;
          return await _finish(
            key,
            DownloadReceipt(
              path: partial.destination,
              sizeBytes: partial.total,
              sha256Hex: partial.sha256Hex,
            ),
            recovered: true,
          );
        }
        partial = PausedDownload._(
          partial.destination,
          partial.received,
          partial.total,
          partial.sha256Hex,
          partial.prefixSha256,
          target,
          prefixAlgorithm: partial.prefixAlgorithm,
          readyToSave: true,
        );
        _paused[key] = partial;
      }
      await target.suspend();
      // 待保存期间文件也可能被修改，每次重试必须重新核验实际内容。
      final actual = await sha256
          .bind(_stored(target, partial.total, token))
          .single;
      if (actual.toString() != partial.sha256Hex) {
        throw const DownloadException('临时文件内容已改变，不能保存，请取消任务后重新下载');
      }
      final path = destination ?? partial.destination;
      await _checkCapacity(
        path,
        path == partial.destination ? 0 : partial.total,
      );
      token.check();
      if (path != partial.destination) {
        pending = await targets.create(path);
        final replacement = pending;
        if (replacement is! ResumableDownloadTarget) {
          throw const DownloadException('当前保存适配器不支持另存');
        }
        final prefix = CheckpointDigest();
        await for (final bytes in _stored(target, partial.total, token)) {
          await replacement.write(bytes);
          prefix.add(bytes);
        }
        await replacement.suspend();
        final copied = await sha256
            .bind(_stored(replacement, partial.total, token))
            .single;
        if (copied.toString() != partial.sha256Hex) {
          throw const DownloadException('另存临时文件校验失败，原内容仍保留');
        }
        token.check();
        final next = PausedDownload._(
          path,
          partial.total,
          partial.total,
          partial.sha256Hex,
          prefix.snapshot,
          replacement,
          prefixAlgorithm: CheckpointDigest.algorithm,
          readyToSave: true,
        );
        await _persistPaused(key, next);
        // 记录保存成功后立即发布新引用；退出或取消从此只处理新目标。
        _paused[key] = next;
        partial = next;
        pending = null;
        try {
          await target.abort();
        } catch (_) {
          persistenceWarning = '另存内容已迁移，但旧临时目录清理失败';
        }
        target = replacement;
      }
      token.check();
      await _persistPaused(key, partial);
      await _commit(
        target,
        key,
        partial.destination,
        partial.total,
        token,
        action: action,
      );
      _paused.remove(key);
      return await _finish(
        key,
        DownloadReceipt(
          path: partial.destination,
          sizeBytes: partial.total,
          sha256Hex: partial.sha256Hex,
        ),
      );
    } catch (error) {
      await pending?.abort();
      if (token.isCancelled && !token.isPaused) {
        await discard(terminalId, shareId, version);
      } else {
        _paused[key]?.recoveryError = error is DownloadException
            ? error.message
            : '无法保存文件，可重试保存或另选位置';
      }
      token.check();
      if (error is DownloadException) rethrow;
      throw const DownloadException('无法保存文件，可重试保存或另选位置');
    } finally {
      action?.finish(
        foundSaved
            ? TransferResult.skipped
            : token.isPaused
            ? TransferResult.paused
            : token.isCancelled
            ? TransferResult.cancelled
            : TransferResult.failed,
        failure: foundSaved || token.isCancelled
            ? null
            : TransferFailure.storage,
      );
      _activeCancellation = null;
      _done = null;
      done.complete();
    }
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    if (checkpoints == null) {
      _activeCancellation?.cancel();
    } else {
      _activeCancellation?.pause();
    }
    await _done?.future;
    await _saving;
    if (checkpoints != null) return;
    try {
      await Future.wait(
        _paused.values.map((partial) async => partial._target?.abort()),
      );
    } finally {
      _paused.clear();
    }
  }
}
