import 'dart:io';

import '../core/transfer/download_storage_error.dart';

/// Windows 系统码只在平台层解释；不根据可本地化的错误字符串猜测原因。
DownloadStorageException windowsDownloadError(
  int code,
  DownloadStorageStage stage,
) => DownloadStorageException(
  switch (code) {
    39 || 112 => DownloadStorageIssue.diskFull,
    5 || 1314 => DownloadStorageIssue.permissionDenied,
    32 || 33 => DownloadStorageIssue.fileBusy,
    80 || 183 => DownloadStorageIssue.targetExists,
    19 => DownloadStorageIssue.readOnly,
    2 ||
    3 ||
    15 ||
    21 ||
    53 ||
    64 ||
    67 ||
    123 ||
    161 ||
    206 => DownloadStorageIssue.pathUnavailable,
    _ => DownloadStorageIssue.unknown,
  },
  stage,
  osErrorCode: code,
);

Future<T> withDownloadStorage<T>(
  DownloadStorageStage stage,
  Future<T> Function() action,
) async {
  try {
    return await action();
  } on FileSystemException catch (error) {
    if (Platform.isWindows) {
      throw windowsDownloadError(error.osError?.errorCode ?? 0, stage);
    }
    throw DownloadStorageException(
      DownloadStorageIssue.unknown,
      stage,
      osErrorCode: error.osError?.errorCode,
    );
  }
}
