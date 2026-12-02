import 'dart:convert';
import 'dart:io';

import 'file_subscription.dart';
import '../protocol/shared_catalog.dart';
import 'file_replacement.dart';
import 'terminal_identity.dart';

/// 新版接收意图独立于旧订阅保存，重启后仍能区分两种版本，不自动接受来源的新变化。
class SubscriptionUpdate {
  SubscriptionUpdate({
    required this.previous,
    required this.file,
    required this.destination,
    this.replacement,
    this.taskId,
  }) {
    if ((taskId != null && !TerminalIdentity.isValidId(taskId!)) ||
        previous.file.shareId != file.shareId ||
        previous.file.version == file.version ||
        !file.available ||
        file.contentSha256 == null ||
        !File(destination).isAbsolute ||
        destination.length > 32767 ||
        destination.contains('\u0000') ||
        (replacement != null && destination != replacement!.incoming)) {
      throw const FormatException('新版另存任务无效');
    }
  }
  final FileSubscription previous;
  final SharedFileMetadata file;
  final String destination;
  final FileReplacement? replacement;
  // 更新意图先于接收保存，任务号让离线补登记和覆盖后的历史继续对应原下载。
  final String? taskId;
  (String, String) get key => previous.key;
  (String, String, String) get downloadKey =>
      (previous.sourceTerminalId, file.shareId, file.version);
  bool matches(FileSubscription subscription) =>
      jsonEncode(previous.toJson()) == jsonEncode(subscription.toJson());
  FileSubscription get candidate => FileSubscription(
    sourceTerminalId: previous.sourceTerminalId,
    sourceName: previous.sourceName,
    sourcePlatform: previous.sourcePlatform,
    createdAt: previous.createdAt,
    file: file,
  );
  Map<String, Object> toJson() => {
    'previous': previous.toJson(),
    'file': file.toJson(),
    'destination': destination,
    'taskId': ?taskId,
    if (replacement != null) 'replacement': replacement!.toJson(),
  };
  factory SubscriptionUpdate.fromJson(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['destination'] is! String ||
        (value.containsKey('taskId') && value['taskId'] is! String)) {
      throw const FormatException('新版另存记录格式无效');
    }
    return SubscriptionUpdate(
      previous: FileSubscription.fromJson(value['previous']),
      file: SharedFileMetadata.fromJson(value['file']),
      destination: value['destination'] as String,
      taskId: value['taskId'] as String?,
      replacement: value.containsKey('replacement')
          ? FileReplacement.fromJson(value['replacement'])
          : null,
    );
  }
}
