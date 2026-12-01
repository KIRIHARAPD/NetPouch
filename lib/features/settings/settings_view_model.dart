import 'package:flutter/foundation.dart';

import '../../core/models/terminal_identity.dart';
import '../../core/terminal/terminal_identity_repository.dart';

/// 管理改名表单的校验、保存状态和中文错误，不直接读写存储文件。
class SettingsViewModel extends ChangeNotifier {
  SettingsViewModel({required this._terminalRepository});
  final TerminalIdentityRepository _terminalRepository;
  bool _saving = false;
  bool _disposed = false;
  String? _error;

  TerminalIdentity get identity => _terminalRepository.identity;
  bool get saving => _saving;
  String? get error => _error;

  /// 拒绝重复保存；页面退出后仍允许已提交写入完成，但不再通知界面。
  Future<bool> saveName(String name) async {
    if (_saving || _disposed) return false;
    _error = null;
    if (!TerminalIdentity.isValidName(name.trim())) {
      _error = '请输入 1–40 个字符的终端名称';
      notifyListeners();
      return false;
    }
    _saving = true;
    notifyListeners();
    try {
      await _terminalRepository.rename(name);
      return true;
    } on Exception {
      _error = '无法保存终端名称，请重试';
      return false;
    } finally {
      _saving = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
