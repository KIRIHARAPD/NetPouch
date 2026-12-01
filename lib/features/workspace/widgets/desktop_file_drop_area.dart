import 'package:desktop_drop/desktop_drop.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';

/// 接收本机普通文件，不展开文件夹或接收拖放源生成的临时副本。
/// 封装桌面拖放插件和悬停反馈，只把普通本机文件路径交给业务层。
class DesktopFileDropArea extends StatefulWidget {
  const DesktopFileDropArea({
    required this.enabled,
    required this.onEntered,
    required this.onFilesDropped,
    required this.onRejected,
    required this.child,
    super.key,
  });

  final bool enabled;
  final VoidCallback onEntered;
  final Future<void> Function(List<String>) onFilesDropped;
  final ValueChanged<String> onRejected;
  final Widget child;

  @override
  State<DesktopFileDropArea> createState() => _DesktopFileDropAreaState();
}

class _DesktopFileDropAreaState extends State<DesktopFileDropArea> {
  bool _hovering = false;

  @override
  void didUpdateWidget(DesktopFileDropArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) _hovering = false;
  }

  void _setHover(bool value) {
    if (mounted && _hovering != value) setState(() => _hovering = value);
  }

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      enable: widget.enabled,
      onDragEntered: (_) {
        if (!widget.enabled) return;
        _setHover(true);
        widget.onEntered();
      },
      onDragExited: (_) => _setHover(false),
      onDragDone: (details) async {
        _setHover(false);
        if (!widget.enabled || details.files.isEmpty) return;
        if (details.files.any(
          (file) =>
              file is DropItemDirectory ||
              file.fromPromise ||
              file.path.trim().isEmpty,
        )) {
          widget.onRejected('请拖入本机普通文件，暂不支持文件夹或临时文件');
          return;
        }
        await widget.onFilesDropped([
          for (final file in details.files) file.path,
        ]);
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_hovering && widget.enabled)
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.92),
                  border: Border.all(color: AppColors.text, width: 2),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: const Center(
                  child: Text(
                    '松开鼠标即可共享文件',
                    style: TextStyle(color: AppColors.text),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
