import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;
import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../core/ports/download_target.dart';
import '../core/transfer/download_models.dart';
import '../core/transfer/download_checkpoint.dart';
import '../core/transfer/checkpoint_digest.dart';
import '../core/ports/download_disk_space.dart';
import '../core/transfer/download_storage_error.dart';
import 'windows_download_disk_space.dart';
import 'windows_download_storage.dart';

/// 首版 Windows 接收：同目录临时文件，校验后原子移动且拒绝覆盖任何已有目标。
class LocalDownloadTargetFactory
    implements PersistentDownloadTargetFactory, DownloadCapacityGuard {
  LocalDownloadTargetFactory({
    DownloadDiskSpace? diskSpace,
    this.reserveBytes = 1024 * 1024,
  }) : diskSpace = diskSpace ?? WindowsDownloadDiskSpace() {
    if (reserveBytes < 0) throw ArgumentError('磁盘保留空间不能为负数');
  }
  final DownloadDiskSpace diskSpace;
  final int reserveBytes;

  @override
  Future<void> ensureCapacity(String destination, int additionalBytes) =>
      withDownloadStorage(DownloadStorageStage.capacity, () async {
        if (additionalBytes < 0) throw ArgumentError('所需新增空间不能为负数');
        final parent = await File(destination).absolute.parent
            .resolveSymbolicLinks();
        if (await diskSpace.availableBytes(parent) <
            additionalBytes + reserveBytes) {
          throw DownloadStorageException(
            DownloadStorageIssue.diskFull,
            DownloadStorageStage.capacity,
          );
        }
      });

  @override
  Future<DownloadTarget> create(String destination) => withDownloadStorage(
    DownloadStorageStage.prepare,
    () => _create(destination),
  );
  Future<DownloadTarget> _create(String destination) async {
    if (!Platform.isWindows) throw const DownloadException('当前平台暂不支持保存下载文件');
    final target = File(destination).absolute;
    if (await FileSystemEntity.type(target.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw DownloadStorageException(
        DownloadStorageIssue.targetExists,
        DownloadStorageStage.prepare,
      );
    }
    final parent = await target.parent.resolveSymbolicLinks();
    final temporaryId = const Uuid().v4();
    final directory = await Directory('$parent/.netpouch-$temporaryId')
        .create();
    try {
      await File('${directory.path}/owner')
          .writeAsString(temporaryId, flush: true);
      final file = File('${directory.path}/content.part');
      return _LocalDownloadTarget(
        target,
        directory,
        file,
        await file.open(mode: FileMode.writeOnly),
        temporaryId,
        parent,
      );
    } catch (_) {
      try {
        final part = File('${directory.path}/content.part');
        if (await part.exists()) await part.delete();
        final owner = File('${directory.path}/owner');
        if (await owner.exists()) await owner.delete();
        await directory.delete();
      } catch (_) {
        // 清理失败不能掩盖最初的容量或权限原因，也不扩大到递归删除。
      }
      rethrow;
    }
  }

  @override
  Future<PersistentDownloadTarget?> restore(DownloadCheckpoint checkpoint) =>
      withDownloadStorage(
        DownloadStorageStage.read,
        () => _restore(checkpoint),
      );
  Future<PersistentDownloadTarget?> _restore(
    DownloadCheckpoint checkpoint,
  ) async {
    if (!Platform.isWindows) throw const DownloadException('当前平台暂不支持恢复下载');
    final destination = File(checkpoint.destination);
    if (!destination.isAbsolute ||
        !Directory(checkpoint.parentPath).isAbsolute) {
      throw const DownloadException('下载检查点的保存路径无效');
    }
    final parent = await destination.absolute.parent.resolveSymbolicLinks();
    if (parent != checkpoint.parentPath) {
      throw const DownloadException('下载保存目录已改变');
    }
    final directory = Directory('$parent/.netpouch-${checkpoint.temporaryId}');
    final file = File('${directory.path}/content.part');
    final kind = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (kind == FileSystemEntityType.notFound ||
        (kind == FileSystemEntityType.directory &&
            await FileSystemEntity.type(file.path, followLinks: false) ==
                FileSystemEntityType.notFound)) {
      // 提交成功后检查点删除可能尚未完成。只读取目标核验，绝不覆盖或删除它。
      if (checkpoint.received == checkpoint.total &&
          await FileSystemEntity.type(destination.path, followLinks: false) ==
              FileSystemEntityType.file &&
          await destination.length() == checkpoint.total &&
          (await sha256.bind(destination.openRead()).single).toString() ==
              checkpoint.sha256Hex) {
        return null;
      }
      throw const DownloadException('下载临时文件不存在，请取消任务后重新下载');
    }
    final owner = File('${directory.path}/owner');
    if (kind != FileSystemEntityType.directory ||
        await FileSystemEntity.type(owner.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await owner.length() != checkpoint.temporaryId.length ||
        await owner.readAsString() != checkpoint.temporaryId) {
      throw const DownloadException('下载临时目录归属无法确认');
    }
    final target = _LocalDownloadTarget(
      destination,
      directory,
      file,
      null,
      checkpoint.temporaryId,
      parent,
    );
    if (await target.length() < checkpoint.received) {
      throw const DownloadException('下载临时文件与检查点不匹配');
    }
    final prefix = file.openRead(0, checkpoint.received);
    final actual = checkpoint.prefixAlgorithm == CheckpointDigest.algorithm
        ? await CheckpointDigest.of(prefix)
        : (await sha256.bind(prefix).single).toString();
    if (actual != checkpoint.prefixSha256) {
      throw const DownloadException('下载临时文件与检查点不匹配');
    }
    // 崩溃前已写入但未确认的尾部不参与恢复，先核验前缀再截回已保存偏移。
    if (await target.length() > checkpoint.received) {
      final writer = await file.open(mode: FileMode.writeOnlyAppend);
      try {
        await writer.truncate(checkpoint.received);
        await writer.flush();
      } finally {
        await writer.close();
      }
    }
    return target;
  }
}

class _LocalDownloadTarget implements PersistentDownloadTarget {
  _LocalDownloadTarget(
    this.target,
    this.directory,
    this.temporary,
    this.writer,
    this.temporaryId,
    this.parentPath,
  );
  @override
  final String temporaryId;
  @override
  final String parentPath;
  final File target;
  final Directory directory;
  final File temporary;
  RandomAccessFile? writer;
  bool committed = false;

  @override
  Future<void> flush() => withDownloadStorage(
    DownloadStorageStage.write,
    () async => writer?.flush(),
  );

  Future<void> _removeOwnedDirectory() async {
    final owner = File('${directory.path}/owner');
    if (await owner.exists()) await owner.delete();
    if (await directory.exists()) await directory.delete();
  }

  @override
  Future<void> suspend() =>
      withDownloadStorage(DownloadStorageStage.write, () async {
        final current = writer;
        if (current == null) return;
        // 即使刷新失败也关闭句柄，使保存断点或下次恢复仍能处理未确认尾部。
        Object? failure;
        StackTrace? trace;
        try {
          await current.flush();
        } catch (error, stack) {
          failure = error;
          trace = stack;
        }
        try {
          await current.close();
        } catch (error, stack) {
          failure ??= error;
          trace ??= stack;
        }
        writer = null;
        if (failure != null) Error.throwWithStackTrace(failure, trace!);
      });

  Future<void> _ensureRegular() async {
    if (await FileSystemEntity.type(temporary.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw DownloadStorageException(
        DownloadStorageIssue.pathUnavailable,
        DownloadStorageStage.read,
      );
    }
  }

  @override
  Future<int> length() =>
      withDownloadStorage(DownloadStorageStage.read, () async {
        await _ensureRegular();
        return temporary.length();
      });

  @override
  Stream<List<int>> readPartial() async* {
    try {
      await _ensureRegular();
      yield* temporary.openRead();
    } on FileSystemException catch (error) {
      throw windowsDownloadError(
        error.osError?.errorCode ?? 0,
        DownloadStorageStage.read,
      );
    }
  }

  @override
  Future<void> reopen(int expectedLength) =>
      withDownloadStorage(DownloadStorageStage.write, () async {
        // 追加模式不截断前缀；打开前后都检查长度，版本及前缀摘要由传输服务验证。
        if (await length() != expectedLength) {
          throw const DownloadException('续传临时文件长度已改变');
        }
        writer = await temporary.open(mode: FileMode.writeOnlyAppend);
        if (await writer!.length() != expectedLength) {
          await writer!.close();
          writer = null;
          throw const DownloadException('续传临时文件长度已改变');
        }
      });

  @override
  Future<void> write(List<int> bytes) =>
      withDownloadStorage(DownloadStorageStage.write, () async {
        await writer!.writeFrom(bytes);
      });

  String _nativePath(String path) {
    final normalized = path.replaceAll('/', '\\');
    if (normalized.startsWith(r'\\?\')) return normalized;
    return normalized.startsWith(r'\\')
        ? r'\\?\UNC\' + normalized.substring(2)
        : r'\\?\' + normalized;
  }

  @override
  Future<void> commit({required void Function() checkCancelled}) async {
    await suspend();
    checkCancelled();
    // 不使用会覆盖目标的 Dart rename；flags=0 保证提交时新出现的文件也被保留。
    final moved = using(
      (arena) => win32.MoveFileEx(
        win32.PCWSTR(
          _nativePath(temporary.path).toNativeUtf16(allocator: arena),
        ),
        win32.PCWSTR(_nativePath(target.path).toNativeUtf16(allocator: arena)),
        const win32.MOVE_FILE_FLAGS(0),
      ),
    );
    if (!moved.value) {
      throw windowsDownloadError(moved.error.code, DownloadStorageStage.commit);
    }
    committed = true;
    // 目标已经提交成功，空目录清理失败不能把成功文件误报为下载失败。
    try {
      await _removeOwnedDirectory();
    } catch (_) {}
  }

  @override
  Future<void> abort() =>
      withDownloadStorage(DownloadStorageStage.cleanup, () async {
        await writer?.close();
        writer = null;
        if (!committed && await temporary.exists()) await temporary.delete();
        // 只删除本次创建的空临时目录，不递归删除用户选定的目录。
        await _removeOwnedDirectory();
      });
}
