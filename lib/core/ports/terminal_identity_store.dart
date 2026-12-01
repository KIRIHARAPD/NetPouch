import '../models/terminal_identity.dart';

/// 身份持久化与实例锁的边界；close 释放存储持有的资源。
abstract interface class TerminalIdentityStore {
  Future<TerminalIdentity> loadOrCreate();
  Future<void> save(TerminalIdentity identity);
  Future<void> close();
}
