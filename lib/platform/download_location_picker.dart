import 'package:file_selector/file_selector.dart';

/// 名称仅作为保存对话框的建议，最终路径只能来自用户的明确选择。
class DownloadLocationPicker {
  Future<String?> choose(String suggestedName) async => (await getSaveLocation(
    suggestedName: suggestedName,
    confirmButtonText: '保存',
  ))?.path;
}
