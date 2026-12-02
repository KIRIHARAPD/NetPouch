import 'dart:ffi';
import 'dart:convert';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:uuid/uuid.dart';
import 'package:win32/win32.dart' as win32;

import '../core/models/file_replacement.dart';
import '../core/models/shared_file.dart';
import '../core/models/source_file_snapshot.dart';
import '../core/ports/file_replacement_service.dart';
import '../core/sharing/source_file_inspector.dart';
import '../core/transfer/download_models.dart';
import '../core/transfer/download_storage_error.dart';
import 'local_source_file_access.dart';
import 'windows_download_storage.dart';

/// 原生调用隔离后，可精确模拟 ReplaceFile 的部分失败，不改动系统权限或耗尽磁盘。
abstract interface class ReplacementNative {
  Future<int> replace(String target, String incoming, String backup);
  Future<int> restore(String backup, String target);
}

String _nativePath(String path) {
  final normalized = path.replaceAll('/', '\\');
  if (normalized.startsWith(r'\\?\')) return normalized;
  return normalized.startsWith(r'\\')
      ? r'\\?\UNC\' + normalized.substring(2)
      : r'\\?\' + normalized;
}

class WindowsReplacementNative implements ReplacementNative {
  // 当前 win32 包未导出 ReplaceFileW，按微软原型绑定；错误码在释放原生字符串前读取。
  late final _replace = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<
        Int32 Function(
          Pointer<Utf16>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
          Pointer<Void>,
          Pointer<Void>,
        ),
        int Function(
          Pointer<Utf16>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
          Pointer<Void>,
          Pointer<Void>,
        )
      >('ReplaceFileW');
  @override
  Future<int> replace(String target, String incoming, String backup) async {
    win32.GetLastError();
    final call = _replace;
    return using((arena) {
      final result = call(
        _nativePath(target).toNativeUtf16(allocator: arena),
        _nativePath(incoming).toNativeUtf16(allocator: arena),
        _nativePath(backup).toNativeUtf16(allocator: arena),
        0,
        nullptr,
        nullptr,
      );
      return result != 0 ? 0 : win32.GetLastError().code;
    });
  }

  @override
  Future<int> restore(String backup, String target) async {
    final result = using(
      (arena) => win32.MoveFileEx(
        win32.PCWSTR(_nativePath(backup).toNativeUtf16(allocator: arena)),
        win32.PCWSTR(_nativePath(target).toNativeUtf16(allocator: arena)),
        const win32.MOVE_FILE_FLAGS(0),
      ),
    );
    return result.value ? 0 : result.error.code;
  }
}

/// 新版完整接收后调用 ReplaceFile 并保留旧文件备份，不先删除目标或使用覆盖式 rename。
/// 路径检查并非操作系统级条件交换，备份不自动删除，以保留最后窗口内的并发修改。
class WindowsFileReplacement implements FileReplacementService {
  WindowsFileReplacement({
    ReplacementNative? native,
    SourceFileInspector? inspector,
  }) : native = native ?? WindowsReplacementNative(),
       inspector =
           inspector ?? SourceFileInspector(access: LocalSourceFileAccess());
  final ReplacementNative native;
  final SourceFileInspector inspector;

  @override
  Future<ReplacementApproval> inspect(
    String target,
    TransferCancellation token,
  ) async {
    token.check();
    final cancellation = SourceInspectionCancellation();
    final unregister = token.listen(cancellation.cancel);
    try {
      final absolute = File(target).absolute.path;
      final snapshot = await inspector.inspect(
        SharedFile(
          name: '',
          path: absolute,
          referenceKey: absolute,
          sizeBytes: 0,
        ),
        cancellation: cancellation,
      );
      token.check();
      return ReplacementApproval(
        path: absolute,
        content: snapshot.contentVersion,
        stamp: snapshot.stamp,
      );
    } on SourceFileInspectionException {
      token.check();
      throw const DownloadException('无法稳定读取覆盖目标，请确认文件仍存在、未被占用且是普通文件');
    } finally {
      unregister();
    }
  }

  @override
  Future<FileReplacement> prepare(
    ReplacementApproval approval,
    TransferCancellation token,
  ) async {
    if (!Platform.isWindows) throw const DownloadException('当前平台暂不支持覆盖更新');
    token.check();
    final parent = await File(approval.path).parent.resolveSymbolicLinks();
    final plan = FileReplacement(
      id: const Uuid().v4(),
      target: approval.path,
      parent: parent,
    );
    await Directory(plan.directory).create();
    try {
      await File('${plan.directory}/owner').writeAsString(plan.id, flush: true);
      token.check();
      return plan;
    } catch (_) {
      await discardEmpty(plan);
      rethrow;
    }
  }

  Future<bool> _regular(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) ==
      FileSystemEntityType.file;
  Future<bool> _missing(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) ==
      FileSystemEntityType.notFound;
  Future<void> _validate(FileReplacement plan) async {
    if (!Platform.isWindows ||
        await File(plan.target).parent.resolveSymbolicLinks() != plan.parent ||
        await FileSystemEntity.type(plan.directory, followLinks: false) !=
            FileSystemEntityType.directory ||
        !await _regular('${plan.directory}/owner') ||
        await File('${plan.directory}/owner').length() != plan.id.length ||
        await File('${plan.directory}/owner').readAsString() != plan.id) {
      throw const DownloadException('覆盖目录已变化或归属无法确认，文件保持不变');
    }
  }

  Future<bool> _matches(
    String path,
    FileContentVersion content,
    TransferCancellation token,
  ) async {
    if (!await _regular(path)) return false;
    try {
      return (await inspect(path, token)).content == content;
    } on DownloadException {
      token.check();
      return false;
    }
  }

  @override
  Future<DownloadReceipt?> installed(
    FileReplacement plan,
    FileContentVersion incoming,
    TransferCancellation token,
  ) async {
    await _validate(plan);
    token.check();
    // 不能仅凭目标摘要相同就认定覆盖发生；要求已有持久化提交意图、备份和新版源文件已移走。
    if (!plan.started ||
        !await _missing(plan.incoming) ||
        !await _regular(plan.backup)) {
      return null;
    }
    if (!await _matches(plan.target, incoming, token)) {
      throw DownloadException('覆盖后的目标已变化，不能更新订阅。旧文件备份：${plan.backup}');
    }
    return DownloadReceipt(
      path: plan.target,
      sizeBytes: incoming.sizeBytes,
      sha256Hex: incoming.sha256Hex,
    );
  }

  @override
  Future<DownloadReceipt> replace(
    FileReplacement plan,
    FileContentVersion incoming,
    ReplacementApproval? approval,
    TransferCancellation token, {
    required void Function() checkCurrent,
  }) async {
    await _validate(plan);
    token.check();
    final completed = await installed(plan, incoming, token);
    if (completed != null) return completed;
    // 1177 或进程中断可能已把原文件改名到备份位置，只在目标缺失时无覆盖地恢复。
    if (plan.started &&
        await _missing(plan.target) &&
        await _regular(plan.backup)) {
      await _restoreMissing(plan, token);
      throw const DownloadException('已恢复旧文件，请重新确认覆盖');
    }
    if (approval == null ||
        approval.path != plan.target ||
        !plan.started ||
        approval.content != plan.previousContent) {
      throw const DownloadException('请重新确认覆盖，重启后不会沿用上次许可');
    }
    if (!await _missing(plan.backup)) {
      throw DownloadException('旧文件备份已存在，不能重复覆盖。备份位置：${plan.backup}');
    }
    if (!await _matches(plan.incoming, incoming, token)) {
      throw const DownloadException('已接收的新版内容已变化，不能覆盖原文件');
    }
    token.check();
    // 备份与原路径的对应关系随目录保留，完成后清理任务清单也不会丢失恢复线索。
    await File('${plan.directory}/replacement.json')
        .writeAsString(jsonEncode(plan.toJson()), flush: true);
    token.check();
    // 写入恢复说明期间订阅或文件也可能变化，紧邻系统调用再读一次目标。
    final finalTarget = await inspect(plan.target, token);
    if (finalTarget.content != approval.content ||
        !finalTarget.stamp.matches(approval.stamp)) {
      throw const DownloadException('提交前本地文件再次变化，未覆盖，请重新确认');
    }
    checkCurrent();
    final code = await native.replace(plan.target, plan.incoming, plan.backup);
    if (code != 0) {
      // 原生失败后仍执行必要恢复，不让刚到达的取消跳过旧文件保护。
      await _restoreMissing(plan, TransferCancellation());
      if (await _regular(plan.backup)) {
        throw DownloadException('覆盖失败，旧文件保留在备份位置：${plan.backup}');
      }
      throw windowsDownloadError(code, DownloadStorageStage.commit);
    }
    // 原生提交成功即以磁盘结果为准；取消不能把已覆盖的文件当成未完成临时文件删除。
    final receipt = await installed(plan, incoming, TransferCancellation());
    if (receipt == null) {
      throw DownloadException('覆盖结果无法确认，文件与备份已保留：${plan.backup}');
    }
    return receipt;
  }

  Future<void> _restoreMissing(
    FileReplacement plan,
    TransferCancellation token,
  ) async {
    if (!await _missing(plan.target) || !await _regular(plan.backup)) return;
    token.check();
    if (plan.previousContent == null ||
        !await _matches(plan.backup, plan.previousContent!, token)) {
      throw DownloadException('备份内容需要人工确认，未改动目标。备份位置：${plan.backup}');
    }
    final code = await native.restore(plan.backup, plan.target);
    if (code != 0) throw DownloadException('旧文件恢复失败，备份仍保留：${plan.backup}');
  }

  @override
  Future<void> discardEmpty(FileReplacement plan) async {
    try {
      await _validate(plan);
      final entries = await Directory(plan.directory)
          .list(followLinks: false)
          .toList();
      if (entries.length == 1 &&
          entries.single is File &&
          entries.single.uri.pathSegments.last == 'owner') {
        await File('${plan.directory}/owner').delete();
        await Directory(plan.directory).delete();
      }
    } catch (_) {
      /* 清理仅限空目录，任何文件、备份或未知实体都保留。 */
    }
  }
}
