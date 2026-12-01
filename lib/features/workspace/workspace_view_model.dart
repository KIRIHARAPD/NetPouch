import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/models/shared_file.dart';
import '../../core/sharing/shared_files_repository.dart';
import '../../platform/file_selection_service.dart';
import '../../core/sharing/shared_sources_service.dart';

/// 本机文件页的两个分类，与当前选择的远端终端分开管理。
enum FileSection {
  shared('我共享的'),
  subscribed('我订阅的');

  const FileSection(this.label);

  final String label;
}

/// 编排文件选择、拖放与撤销共享，只向页面暴露状态和中文错误。
class WorkspaceViewModel extends ChangeNotifier {
  WorkspaceViewModel({
    required this._sharedFilesRepository,
    required this._fileSelectionService,
    SharedSourcesService? sharedSources,
  }) {
    _filesChanged = _sharedFilesRepository.changes.listen((_) {
      if (!_disposed) notifyListeners();
    });
    setSharedSources(sharedSources);
  }

  late final StreamSubscription<List<SharedFile>> _filesChanged;
  StreamSubscription<Map<String, SharedSourceStatus>>? _sourcesChanged;
  SharedSourcesService? _sharedSources;
  void setSharedSources(SharedSourcesService? sources) {
    if (identical(sources, _sharedSources)) return;
    unawaited(_sourcesChanged?.cancel());
    _sharedSources = sources;
    _sourcesChanged = sources?.changes.listen((_) {
      if (!_disposed) notifyListeners();
    });
  }

  String sourceStatus(SharedFile file) => _sharedSources == null
      ? '已添加'
      : _sharedSources!.isClosed
      ? '尚未检查'
      : (_sharedSources!.statusOf(file.shareId!) ?? SharedSourceStatus.checking)
            .label;
  Future<void>? refreshSources() => _sharedSources?.refresh();
  bool get canCheckSources =>
      _sharedSources != null && !_sharedSources!.isClosed;

  final SharedFilesRepository _sharedFilesRepository;
  final FileSelectionService _fileSelectionService;
  FileSection _section = FileSection.shared;
  bool _isSelecting = false;
  bool _disposed = false;
  String? _errorMessage;

  FileSection get section => _section;
  List<SharedFile> get sharedFiles => _sharedFilesRepository.files;
  bool get isSelecting => _isSelecting;
  String? get errorMessage => _errorMessage;

  void selectSection(FileSection section) {
    if (_disposed || _section == section) return;

    _section = section;
    notifyListeners();
  }

  Future<void> shareFiles() => _addFiles(_fileSelectionService.selectFiles);

  Future<void> shareDroppedFiles(Iterable<String> paths) {
    if (_isSelecting || _disposed) return Future.value();
    final incoming = paths.toList();
    if (incoming.isEmpty) return Future.value();
    _section = FileSection.shared;
    return _addFiles(
      () => _fileSelectionService.readFiles(incoming),
      loadError: '无法添加文件，请确认拖入的是可读取的普通文件',
    );
  }

  /// 读取与保存分开归因；页面销毁后不再通知，也不提交尚未读取完的选择。
  Future<void> _addFiles(
    Future<List<SharedFile>> Function() loadFiles, {
    String loadError = '无法添加文件，请重新选择',
  }) async {
    if (_isSelecting || _disposed) return;
    _isSelecting = true;
    _errorMessage = null;
    notifyListeners();

    var saving = false;
    try {
      final files = await loadFiles();
      if (_disposed || files.isEmpty) return;
      saving = true;
      await _sharedFilesRepository.addAll(files);
      _section = FileSection.shared;
    } on Exception {
      if (!_disposed) _errorMessage = saving ? '无法保存共享清单，请重试' : loadError;
    } finally {
      _isSelecting = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> stopSharing(SharedFile file) async {
    if (_isSelecting || _disposed) return;
    _isSelecting = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _sharedFilesRepository.remove(file);
    } on Exception {
      if (!_disposed) _errorMessage = '无法保存共享清单，请重试';
    } finally {
      _isSelecting = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_filesChanged.cancel());
    unawaited(_sourcesChanged?.cancel());
    super.dispose();
  }
}
