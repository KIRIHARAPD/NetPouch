import 'terminal_identity.dart';

enum TransferDirection { incoming, outgoing }

enum TransferActivity { request, save, stage, relocate, recovery, cancel }

enum TransferResult {
  active,
  received,
  sent,
  saved,
  recovered,
  skipped,
  rejected,
  failed,
  paused,
  cancelled,
  interrupted,
}

enum TransferFailure {
  network,
  storage,
  protocol,
  unavailable,
  stopped,
  unknown,
}

/// 一条本机观察记录。请求成功只代表本次数据处理结束，不代表对方已保存整份文件。
/// 发出记录中的请求方身份与任务标识均由对方自报，不提供身份认证。
class TransferRecord {
  TransferRecord({
    required this.id,
    required this.taskId,
    required this.localTerminalId,
    required this.providerId,
    required this.requesterId,
    required this.shareId,
    required this.version,
    required this.name,
    required this.fileSize,
    required this.direction,
    required this.activity,
    required this.startedAt,
    this.attemptId,
    this.requestedVersion,
    this.localPath,
    this.rangeRequested = false,
    this.rangeStart,
    this.rangeEnd,
    this.requestIssued = false,
    this.result = TransferResult.active,
    this.observedBytes = 0,
    this.countersComplete = false,
    this.finishedAt,
    this.elapsedMicros,
    this.httpStatus,
    this.failure,
  }) {
    final ids = [
      id,
      taskId,
      localTerminalId,
      providerId,
      shareId,
      version,
      ?requesterId,
      ?attemptId,
      ?requestedVersion,
    ];
    if (!ids.every(TerminalIdentity.isValidId) ||
        name.isEmpty ||
        name.runes.length > 1024 ||
        RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(name) ||
        [
          fileSize,
          observedBytes,
          ?elapsedMicros,
        ].any((n) => n < 0 || n > 9007199254740991) ||
        (direction == TransferDirection.incoming
            ? requesterId != localTerminalId
            : providerId != localTerminalId) ||
        (direction == TransferDirection.outgoing &&
            activity != TransferActivity.request) ||
        (localPath != null &&
            (direction == TransferDirection.outgoing ||
                localPath!.length > 32767 ||
                localPath!.contains('\u0000'))) ||
        !startedAt.isUtc ||
        (finishedAt != null && !finishedAt!.isUtc) ||
        ((rangeStart == null) != (rangeEnd == null)) ||
        (rangeStart != null &&
            (rangeStart! < 0 ||
                rangeEnd! < rangeStart! ||
                rangeEnd! >= fileSize)) ||
        (httpStatus != null && (httpStatus! < 100 || httpStatus! > 599)) ||
        (result == TransferResult.saved &&
            ![
              TransferActivity.save,
              TransferActivity.stage,
              TransferActivity.relocate,
            ].contains(activity)) ||
        (result == TransferResult.sent &&
            direction != TransferDirection.outgoing) ||
        (result == TransferResult.received &&
            direction != TransferDirection.incoming)) {
      throw const FormatException('传输历史记录无效');
    }
  }
  final String id, taskId, localTerminalId, providerId, shareId, version, name;
  final String? requesterId, attemptId, requestedVersion, localPath;
  final int fileSize, observedBytes;
  final TransferDirection direction;
  final TransferActivity activity;
  final TransferResult result;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final int? rangeStart, rangeEnd, elapsedMicros, httpStatus;
  final bool rangeRequested, requestIssued, countersComplete;
  final TransferFailure? failure;
  bool get isFileSaved =>
      result == TransferResult.saved &&
      (activity == TransferActivity.save ||
          activity == TransferActivity.relocate);
  String get label => switch (result) {
    TransferResult.active => '处理中',
    TransferResult.received => rangeRequested ? '区段已接收' : '数据已接收',
    TransferResult.sent => rangeRequested ? '区段已发送' : '数据已发送',
    TransferResult.saved =>
      activity == TransferActivity.stage ? '接收副本已校验' : '本机文件已保存',
    TransferResult.recovered => '已核验保存结果',
    TransferResult.skipped => '本次未请求内容',
    TransferResult.rejected => '请求被拒绝',
    TransferResult.failed => '失败',
    TransferResult.paused => '已暂停',
    TransferResult.cancelled => '已取消',
    TransferResult.interrupted => '结束状态未知',
  };

  TransferRecord finish({
    required TransferResult result,
    required int bytes,
    required bool issued,
    DateTime? at,
    int? elapsed,
    int? status,
    TransferFailure? failure,
    bool completeCounters = true,
  }) => TransferRecord(
    id: id,
    taskId: taskId,
    localTerminalId: localTerminalId,
    providerId: providerId,
    requesterId: requesterId,
    shareId: shareId,
    version: version,
    name: name,
    fileSize: fileSize,
    direction: direction,
    activity: activity,
    startedAt: startedAt,
    attemptId: attemptId,
    requestedVersion: requestedVersion,
    localPath: localPath,
    rangeRequested: rangeRequested,
    rangeStart: rangeStart,
    rangeEnd: rangeEnd,
    requestIssued: issued,
    result: result,
    observedBytes: bytes,
    countersComplete: completeCounters,
    finishedAt: at,
    elapsedMicros: elapsed,
    httpStatus: status,
    failure: failure,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'taskId': taskId,
    'localTerminalId': localTerminalId,
    'providerId': providerId,
    'requesterId': requesterId,
    'shareId': shareId,
    'version': version,
    'name': name,
    'fileSize': fileSize,
    'direction': direction.name,
    'activity': activity.name,
    'startedAt': startedAt.toIso8601String(),
    'attemptId': attemptId,
    'requestedVersion': requestedVersion,
    'localPath': localPath,
    'rangeRequested': rangeRequested,
    'rangeStart': rangeStart,
    'rangeEnd': rangeEnd,
    'requestIssued': requestIssued,
    'result': result.name,
    'observedBytes': observedBytes,
    'countersComplete': countersComplete,
    'finishedAt': finishedAt?.toIso8601String(),
    'elapsedMicros': elapsedMicros,
    'httpStatus': httpStatus,
    'failure': failure?.name,
  };
  factory TransferRecord.fromJson(Object? value) {
    if (value is! Map<String, dynamic>) throw const FormatException('传输历史格式无效');
    String string(String key) {
      final v = value[key];
      if (v is! String) throw const FormatException('传输历史文本字段无效');
      return v;
    }

    int integer(String key) {
      final v = value[key];
      if (v is! int) throw const FormatException('传输历史数字字段无效');
      return v;
    }

    bool flag(String key) {
      final v = value[key];
      if (v is! bool) throw const FormatException('传输历史状态字段无效');
      return v;
    }

    String? text(String key) {
      if (value[key] == null) return null;
      return string(key);
    }

    int? number(String key) {
      if (value[key] == null) return null;
      return integer(key);
    }

    T enumeration<T extends Enum>(String key, List<T> values) {
      final name = string(key);
      for (final v in values) {
        if (v.name == name) return v;
      }
      throw const FormatException('传输历史枚举字段无效');
    }

    DateTime date(String key) {
      final raw = string(key);
      final v = DateTime.tryParse(raw);
      if (v == null || !v.isUtc || v.toIso8601String() != raw) {
        throw const FormatException('传输历史时间字段无效');
      }
      return v;
    }

    return TransferRecord(
      id: string('id'),
      taskId: string('taskId'),
      localTerminalId: string('localTerminalId'),
      providerId: string('providerId'),
      requesterId: text('requesterId'),
      shareId: string('shareId'),
      version: string('version'),
      name: string('name'),
      fileSize: integer('fileSize'),
      direction: enumeration('direction', TransferDirection.values),
      activity: enumeration('activity', TransferActivity.values),
      startedAt: date('startedAt'),
      attemptId: text('attemptId'),
      requestedVersion: text('requestedVersion'),
      localPath: text('localPath'),
      rangeRequested: flag('rangeRequested'),
      rangeStart: number('rangeStart'),
      rangeEnd: number('rangeEnd'),
      requestIssued: flag('requestIssued'),
      result: enumeration('result', TransferResult.values),
      observedBytes: integer('observedBytes'),
      countersComplete: flag('countersComplete'),
      finishedAt: value['finishedAt'] == null ? null : date('finishedAt'),
      elapsedMicros: number('elapsedMicros'),
      httpStatus: number('httpStatus'),
      failure: value['failure'] == null
          ? null
          : enumeration('failure', TransferFailure.values),
    );
  }
}
