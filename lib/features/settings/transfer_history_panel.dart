import 'package:material_ui/material_ui.dart';

import '../../app/app_theme.dart';
import '../../core/models/transfer_record.dart';
import '../../core/transfer/transfer_history_repository.dart';
import 'transfer_history_view_model.dart';

/// 紧凑历史列表只构建当前页；详情按需展开，窄屏下工具栏和字段自然换行。
class TransferHistoryPanel extends StatefulWidget {
  const TransferHistoryPanel({
    required this.repository,
    this.recordId,
    this.selection = 0,
    super.key,
  });
  final TransferHistoryRepository repository;
  final String? recordId;
  final int selection;
  @override
  State<TransferHistoryPanel> createState() => _TransferHistoryPanelState();
}

class _TransferHistoryPanelState extends State<TransferHistoryPanel> {
  late TransferHistoryViewModel _model;
  String? _expanded;
  bool _confirming = false;
  final _targetKey = GlobalKey();
  bool _missing = false;
  void _reveal() {
    final id = widget.recordId;
    if (id == null || widget.selection == 0) return;
    _missing = !_model.reveal(id);
    _expanded = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _targetKey.currentContext;
      if (mounted && target != null) {
        Scrollable.ensureVisible(
          target,
          duration: const Duration(milliseconds: 200),
        );
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _model = TransferHistoryViewModel(widget.repository);
    _reveal();
  }

  @override
  void didUpdateWidget(covariant TransferHistoryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      _model.dispose();
      _model = TransferHistoryViewModel(widget.repository);
      _expanded = null;
    }
    if (oldWidget.selection != widget.selection ||
        oldWidget.repository != widget.repository) {
      _reveal();
    }
  }

  @override
  void dispose() {
    _model.dispose();
    super.dispose();
  }

  Future<void> _clear() async {
    if (_confirming || _model.busy) return;
    final model = _model;
    final ids = model.clearableIds;
    if (ids.isEmpty) return;
    setState(() => _confirming = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('清理传输历史？'),
          content: Text(
            '清理当前筛选下所有页的 ${ids.length} 条已结束记录。\n不会删除文件、备份或取消传输；处理中及确认后新增的记录会保留。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认清理'),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted && identical(model, _model)) {
        await model.clear(ids);
      }
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _model,
    builder: (context, _) => Container(
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      '传输历史',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '${_model.total} 条',
                      style: const TextStyle(color: AppColors.muted),
                    ),
                    IconButton(
                      tooltip: '历史保留规则',
                      icon: const Icon(Icons.info_outline, size: 18),
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (context) => AlertDialog(
                          scrollable: true,
                          title: const Text('历史保留规则'),
                          content: Text(
                            '最多保留 ${widget.repository.maxRecords} 条记录，总量上限 ${(widget.repository.maxBytes / (1024 * 1024)).toStringAsFixed(0)} MiB。达到上限后停止新增，不自动删除旧记录。清理只移除历史，不删除文件、备份或断点。',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('关闭'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed:
                          _model.busy ||
                              _confirming ||
                              !widget.repository.canWrite ||
                              _model.clearableIds.isEmpty
                          ? null
                          : _clear,
                      child: const Text('清理已结束记录'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final filter in HistoryFilter.values)
                      ChoiceChip(
                        label: Text(filter.label),
                        selected: _model.filter == filter,
                        onSelected: (_) {
                          _expanded = null;
                          _model.select(filter);
                        },
                      ),
                  ],
                ),
                if (_model.warning != null) ...[
                  const SizedBox(height: 8),
                  Text(_model.warning!),
                ],
                if (_model.error != null) ...[
                  const SizedBox(height: 8),
                  Text(_model.error!),
                ],
                if (_missing) Text('该传输记录已清理', key: _targetKey),
                if (widget.repository.canWrite &&
                    widget.repository.hasUnsavedChanges)
                  TextButton(
                    onPressed: _model.busy || widget.repository.isSaving
                        ? null
                        : _model.retrySave,
                    child: Text(
                      widget.repository.isSaving ? '历史正在保存' : '重试保存历史',
                    ),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (_model.visible.isEmpty)
            Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                widget.repository.canWrite ? '暂无传输记录' : '历史暂不可用',
                textAlign: TextAlign.center,
              ),
            )
          else
            for (final record in _model.visible) ...[
              InkWell(
                key: widget.recordId == record.id && widget.selection > 0
                    ? _targetKey
                    : ValueKey(record.id),
                onTap: () => setState(
                  () => _expanded = _expanded == record.id ? null : record.id,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        record.direction == TransferDirection.incoming
                            ? Icons.south_west
                            : Icons.north_east,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              record.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${_activity(record)} · ${record.label}',
                              style: const TextStyle(fontSize: 12),
                            ),
                            Text(
                              _time(record.startedAt),
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppColors.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        _expanded == record.id
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 18,
                      ),
                    ],
                  ),
                ),
              ),
              if (_expanded == record.id) _details(record),
              const Divider(height: 1),
            ],
          Padding(
            padding: const EdgeInsets.all(8),
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text('第 ${_model.page + 1} / ${_model.pageCount} 页'),
                IconButton(
                  tooltip: '上一页',
                  onPressed: _model.page == 0
                      ? null
                      : () {
                          _expanded = null;
                          _model.move(_model.page - 1);
                        },
                  icon: const Icon(Icons.chevron_left),
                ),
                IconButton(
                  tooltip: '下一页',
                  onPressed: _model.page + 1 >= _model.pageCount
                      ? null
                      : () {
                          _expanded = null;
                          _model.move(_model.page + 1);
                        },
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  /// 本机时间仅用于展示；身份和路径允许选择复制，不把本机路径发送到远端。
  Widget _details(TransferRecord r) {
    final fields = <String, String>{
      '方向': r.direction == TransferDirection.incoming ? '接收' : '发送',
      '记录 ID': r.id,
      '任务 ID': r.taskId,
      '尝试 ID': r.attemptId ?? '未提供',
      '提供方 ID': r.providerId,
      '请求方 ID': r.requesterId ?? '未知（旧端或未提供有效身份）',
      '共享 ID': r.shareId,
      '文件版本': r.version,
      if (r.requestedVersion != null) '请求版本': r.requestedVersion!,
      '文件大小': '${r.fileSize} 字节',
      '请求区段': !r.requestIssued
          ? '本次未发起内容请求'
          : r.rangeStart != null
          ? '${r.rangeStart}–${r.rangeEnd}（含首尾）'
          : r.rangeRequested
          ? '无效或无法解析'
          : '整文件',
      '本次字节': r.countersComplete
          ? '${r.observedBytes} 字节'
          : '${r.observedBytes} 字节（计数不完整）',
      '开始时间': _time(r.startedAt),
      '结束时间': r.finishedAt == null ? '尚未记录' : _time(r.finishedAt!),
      '耗时': r.elapsedMicros == null
          ? '未知'
          : '${(r.elapsedMicros! / 1000000).toStringAsFixed(2)} 秒',
      if (r.httpStatus != null) 'HTTP 状态': '${r.httpStatus}',
      if (r.failure != null)
        '错误类型': switch (r.failure!) {
          TransferFailure.network => '网络连接',
          TransferFailure.storage => '本机存储',
          TransferFailure.protocol => '协议或内容校验',
          TransferFailure.unavailable => '来源不可用',
          TransferFailure.stopped => '服务停止',
          TransferFailure.unknown => '未知',
        },
      if (r.localPath != null) '本机位置': r.localPath!,
      '结果': r.label,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (r.direction == TransferDirection.outgoing)
            const Text(
              '发送量按交给连接的数据统计，发送结束不代表对方已保存。',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            ),
          for (final field in fields.entries)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    field.key,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.muted,
                    ),
                  ),
                  SelectableText(
                    field.value,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

String _activity(TransferRecord r) => switch (r.activity) {
  TransferActivity.request =>
    r.direction == TransferDirection.incoming ? '接收请求' : '发送请求',
  TransferActivity.save => '本机保存',
  TransferActivity.stage => '内部接收副本',
  TransferActivity.relocate => '最终位置保存',
  TransferActivity.recovery => '恢复核验',
  TransferActivity.cancel => '撤销任务',
};
String _time(DateTime value) {
  final local = value.toLocal();
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${pad(local.month)}-${pad(local.day)} ${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}';
}
