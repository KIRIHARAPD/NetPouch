import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';
import '../../../core/models/shared_file.dart';

/// 本机文件行，宽屏按列排列，窄屏将状态与操作收进同一张紧凑卡片。
class SharedFileTile extends StatefulWidget {
  const SharedFileTile({
    required this.file,
    required this.onStopSharing,
    this.compact = false,
    this.statusLabel = '已添加',
    super.key,
  });
  final SharedFile file;
  final VoidCallback? onStopSharing;
  final bool compact;
  final String statusLabel;

  static const statusWidth = 140.0;
  static const actionsWidth = 104.0;

  @override
  State<SharedFileTile> createState() => _SharedFileTileState();
}

class _SharedFileTileState extends State<SharedFileTile> {
  bool _hovered = false;

  String get _sizeLabel {
    if (widget.file.sizeBytes < 1024) return '${widget.file.sizeBytes} B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var value = widget.file.sizeBytes / 1024;
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(1)} ${units[unit]}';
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    final extension = widget.file.name.contains('.')
        ? widget.file.name.split('.').last.toUpperCase()
        : 'FILE';
    final fileInfo = Row(
      children: [
        Container(
          width: 28,
          height: 34,
          decoration: BoxDecoration(
            color: AppColors.chrome,
            borderRadius: BorderRadius.circular(3),
          ),
          alignment: Alignment.center,
          child: Text(
            extension.length > 4 ? 'FILE' : extension,
            style: const TextStyle(
              fontSize: 8,
              color: AppColors.muted,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tooltip(
                message: widget.file.name,
                child: Text(
                  widget.file.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                '$_sizeLabel · 本机原文件',
                style: const TextStyle(fontSize: 10, color: AppColors.muted),
              ),
            ],
          ),
        ),
      ],
    );
    final action = TextButton(
      onPressed: widget.onStopSharing,
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: Size(0, compact ? 36 : 28),
        textStyle: const TextStyle(fontFamily: 'Microsoft YaHei', fontSize: 11),
      ),
      child: const Text('停止共享'),
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        color: _hovered ? AppColors.hover : Colors.white,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 16,
          vertical: 11,
        ),
        constraints: BoxConstraints(minHeight: compact ? 96 : 65),
        child: compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  fileInfo,
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.only(left: 38),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.statusLabel,
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.muted,
                            ),
                          ),
                        ),
                        action,
                      ],
                    ),
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(child: fileInfo),
                  const SizedBox(width: 16),
                  SizedBox(
                    width: SharedFileTile.statusWidth,
                    child: Text(
                      widget.statusLabel,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  SizedBox(
                    width: SharedFileTile.actionsWidth,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: action,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
