import 'package:material_ui/material_ui.dart';

import '../../../app/app_theme.dart';
import '../../../core/models/peer.dart';
import '../terminal_selection_view_model.dart';

/// 桌面终端条和移动端弹出列表共用选择状态，打开期间也接收发现更新。
class TerminalSelector extends StatelessWidget {
  const TerminalSelector({
    required this.compact,
    required this.selection,
    super.key,
  });
  final bool compact;
  final TerminalSelectionViewModel selection;

  String _localPlatform(BuildContext context) =>
      switch (Theme.of(context).platform) {
        TargetPlatform.windows => 'Windows',
        TargetPlatform.android => 'Android',
        TargetPlatform.iOS => 'iOS',
        TargetPlatform.macOS => 'macOS',
        TargetPlatform.linux => 'Linux',
        TargetPlatform.fuchsia => 'Fuchsia',
      };

  String _platform(Peer peer) => switch (peer.platform) {
    PeerPlatform.windows => 'Windows',
    PeerPlatform.android => 'Android',
    PeerPlatform.ios => 'iOS',
    PeerPlatform.ipados => 'iPadOS',
    PeerPlatform.macos => 'macOS',
    PeerPlatform.linux => 'Linux',
    PeerPlatform.unknown => '未知平台',
  };

  IconData _icon(Peer? peer) => switch (peer?.platform) {
    PeerPlatform.android || PeerPlatform.ios => Icons.smartphone_outlined,
    PeerPlatform.ipados => Icons.tablet_outlined,
    _ => Icons.computer_outlined,
  };

  Widget _tile(BuildContext context, Peer? peer, {bool inSheet = false}) {
    final id = peer?.terminalId;
    final selected = selection.selectedId == id;
    final name = peer?.name ?? selection.localName;
    final platform = peer == null
        ? '${_localPlatform(context)} · 本机'
        : '${_platform(peer)} · 已核验';
    return Semantics(
      selected: selected,
      child: Tooltip(
        // 同名设备用完整 ID 区分，地址不参与身份展示。
        message: peer == null ? '本机' : '$name\n$id',
        child: Material(
          color: selected ? AppColors.selected : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(5),
            side: BorderSide(
              color: selected ? AppColors.text : AppColors.border,
            ),
          ),
          child: InkWell(
            key: ValueKey('terminal-${id ?? 'local'}'),
            borderRadius: BorderRadius.circular(5),
            onTap: () {
              selection.select(id);
              if (inSheet) Navigator.pop(context);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(_icon(peer), size: 21),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          platform,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10,
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (inSheet && selected) const Icon(Icons.check, size: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openSelector(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .65,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '切换终端',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close, size: 20),
                      tooltip: '关闭',
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: ListenableBuilder(
                    listenable: selection,
                    builder: (context, _) => ListView.separated(
                      itemCount: selection.peers.length + 1,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) => _tile(
                        context,
                        index == 0 ? null : selection.peers[index - 1],
                        inSheet: true,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: selection,
    builder: (context, _) {
      final peer = selection.selectedPeer;
      if (compact) {
        return Material(
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: const BorderSide(color: AppColors.border),
          ),
          child: InkWell(
            onTap: () => _openSelector(context),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(_icon(peer), size: 21),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          peer?.name ?? selection.localName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          peer == null
                              ? '${_localPlatform(context)} · 本机'
                              : _platform(peer),
                          style: const TextStyle(
                            fontSize: 10,
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text('切换终端', style: TextStyle(fontSize: 11)),
                  const Icon(Icons.expand_more, size: 16),
                ],
              ),
            ),
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '终端',
            style: TextStyle(fontSize: 12, color: AppColors.muted),
          ),
          const SizedBox(height: 9),
          // 本机固定在首位，发现较多终端时只滚动右侧列表。
          SizedBox(
            height: 72,
            child: Row(
              children: [
                SizedBox(width: 164, child: _tile(context, null)),
                if (selection.peers.isNotEmpty) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: selection.peers.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, index) => SizedBox(
                        width: 164,
                        child: _tile(context, selection.peers[index]),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      );
    },
  );
}
