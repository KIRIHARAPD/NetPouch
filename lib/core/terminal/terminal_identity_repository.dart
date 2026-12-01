import 'dart:async';

import '../models/terminal_identity.dart';
import '../ports/terminal_identity_store.dart';

/// 保存当前身份并广播改名；先持久化再通知，终端 ID 始终保持不变。
class TerminalIdentityRepository {
  TerminalIdentityRepository({required this._identity, this._store});

  TerminalIdentity _identity;
  final TerminalIdentityStore? _store;
  final _changes = StreamController<TerminalIdentity>.broadcast();
  Future<void> _pending = Future.value();
  bool _closed = false;

  TerminalIdentity get identity => _identity;
  Stream<TerminalIdentity> get changes => _changes.stream;

  /// 串行提交改名，写入失败不改变内存身份，也不阻断下一次保存。
  Future<void> rename(String name) {
    if (_closed) throw StateError('终端身份仓库已关闭');
    final trimmed = name.trim();
    if (!TerminalIdentity.isValidName(trimmed)) {
      throw const FormatException('终端名称无效');
    }
    final operation = _pending.then((_) async {
      if (trimmed == _identity.name) return;
      final next = TerminalIdentity(
        terminalId: _identity.terminalId,
        name: trimmed,
      );
      await _store?.save(next);
      _identity = next;
      _changes.add(next);
    });
    _pending = operation.catchError((Object error) {});
    return operation;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _pending;
    // 释放应用锁时，不等待已暂停的界面事件订阅。
    unawaited(_changes.close());
    await _store?.close();
  }
}
