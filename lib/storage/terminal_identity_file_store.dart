import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

import '../core/models/terminal_identity.dart';
import '../core/ports/terminal_identity_store.dart';

/// 同一数据目录已有持锁实例，防止两个进程同时更改本机身份。
class AppAlreadyRunningException implements Exception {
  @override
  String toString() => 'NetPouch 已在运行';
}

/// 持有进程文件锁并保存 UUIDv4；初始化标记用于识别身份意外丢失。
/// 已有身份损坏或丢失时报告错误，不能悄悄换号导致订阅对应关系失效。
class TerminalIdentityFileStore implements TerminalIdentityStore {
  TerminalIdentityFileStore._(this._directory, this._lock, this._defaultName);

  final Directory _directory;
  final RandomAccessFile _lock;
  final String _defaultName;
  bool _closed = false;

  File get _file => File('${_directory.path}/terminal_identity.json');
  File get _marker => File('${_directory.path}/terminal_identity.initialized');

  /// 先获取目录锁，再读取主机名作为默认显示名；名称不参与 ID 生成。
  static Future<TerminalIdentityFileStore> open(
    Directory directory, {
    String? defaultName,
  }) async {
    await directory.create(recursive: true);
    final lock = await File('${directory.path}/app.lock')
        .open(mode: FileMode.append);
    try {
      await lock.lock();
    } on FileSystemException catch (error) {
      await lock.close();
      if ([11, 32, 33, 35].contains(error.osError?.errorCode)) {
        throw AppAlreadyRunningException();
      }
      rethrow;
    }
    String hostName;
    try {
      hostName = defaultName ?? Platform.localHostname;
    } on Exception {
      hostName = 'NetPouch';
    }
    final host = hostName.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
    final name = String.fromCharCodes(host.runes.take(40));
    return TerminalIdentityFileStore._(
      directory,
      lock,
      name.isEmpty ? 'NetPouch' : name,
    );
  }

  @override
  Future<TerminalIdentity> loadOrCreate() async {
    final String contents;
    try {
      contents = await _file.readAsString();
    } on PathNotFoundException {
      if (await _marker.exists()) {
        throw const FormatException('终端身份文件缺失');
      }
      final identity = TerminalIdentity(
        terminalId: const Uuid().v4(),
        name: _defaultName,
      );
      await save(identity);
      return identity;
    }
    final data = jsonDecode(contents);
    if (data is! Map<String, dynamic> ||
        data['version'] != 1 ||
        data['terminalId'] is! String ||
        !TerminalIdentity.isValidId(data['terminalId'] as String) ||
        data['name'] is! String ||
        !TerminalIdentity.isValidName(data['name'] as String)) {
      throw const FormatException('终端身份数据无效');
    }
    // 初始化标记用于防止静默替换已经建立的终端身份。
    if (!await _marker.exists()) await _marker.writeAsString('1', flush: true);
    return TerminalIdentity(
      terminalId: data['terminalId'] as String,
      name: data['name'] as String,
    );
  }

  @override
  Future<void> save(TerminalIdentity identity) async {
    if (_closed) throw StateError('终端身份存储已关闭');
    if (!TerminalIdentity.isValidId(identity.terminalId) ||
        !TerminalIdentity.isValidName(identity.name)) {
      throw const FormatException('终端身份数据无效');
    }
    final temporary = File('${_file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'version': 1,
        'terminalId': identity.terminalId,
        'name': identity.name,
      }),
      flush: true,
    );
    await temporary.rename(_file.path);
    if (!await _marker.exists()) await _marker.writeAsString('1', flush: true);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _lock.unlock();
    } finally {
      await _lock.close();
    }
  }
}
