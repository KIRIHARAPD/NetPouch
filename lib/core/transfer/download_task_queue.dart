import 'dart:async';
import 'dart:collection';

enum DownloadAdmission { running, waiting, duplicate, full, closed }

/// 入队结果与完成信号分开，重复点击立即返回，不等待原任务结束。
class DownloadTicket {
  DownloadTicket(this.admission, this.done);
  final DownloadAdmission admission;
  final Future<void> done;
}

class _QueuedDownload {
  _QueuedDownload(this.key, this.run, this.onRemoved);
  final (String, String) key;
  final Future<void> Function() run;
  final void Function() onRemoved;
  final done = Completer<void>();
}

/// 接收、选择器与本地保存共用一个运行槽；等待区有界，按用户请求顺序执行。
/// 此队列只保存明确提交的请求，暂停及重启恢复不会自行加入队列。
class DownloadTaskQueue {
  DownloadTaskQueue({this.maxWaiting = 8}) {
    if (maxWaiting < 0) throw ArgumentError('等待任务上限不能小于零');
  }
  final int maxWaiting;
  final _waiting = Queue<_QueuedDownload>();
  _QueuedDownload? _running;
  bool _closed = false;
  bool get busy => _running != null;
  int get waitingCount => _waiting.length;
  bool contains((String, String) key) =>
      _running?.key == key || _waiting.any((job) => job.key == key);

  DownloadTicket submit(
    (String, String) key,
    Future<void> Function() run, {
    required void Function() onRemoved,
  }) {
    if (_closed) {
      return DownloadTicket(DownloadAdmission.closed, Future.value());
    }
    if (contains(key)) {
      return DownloadTicket(DownloadAdmission.duplicate, Future.value());
    }
    if (busy && _waiting.length >= maxWaiting) {
      return DownloadTicket(DownloadAdmission.full, Future.value());
    }
    final job = _QueuedDownload(key, run, onRemoved);
    if (busy) {
      _waiting.addLast(job);
      return DownloadTicket(DownloadAdmission.waiting, job.done.future);
    }
    unawaited(_execute(job));
    return DownloadTicket(DownloadAdmission.running, job.done.future);
  }

  Future<void> _execute(_QueuedDownload job) async {
    _running = job;
    Object? failure;
    StackTrace? trace;
    try {
      await job.run();
    } catch (error, stack) {
      failure = error;
      trace = stack;
    } finally {
      _running = null;
      // 先占用下一任务的槽，再通知上一任务完成，监听器不能趁空隙插队。
      if (!_closed && _waiting.isNotEmpty) {
        unawaited(_execute(_waiting.removeFirst()));
      }
      if (failure == null) {
        job.done.complete();
      } else {
        job.done.completeError(failure, trace);
      }
    }
  }

  /// 只移除等待任务；运行任务由其取消令牌负责结束和释放资源。
  bool remove((String, String) key) {
    final matches = _waiting.where((job) => job.key == key);
    if (matches.isEmpty) return false;
    final job = matches.first;
    _waiting.remove(job);
    job.onRemoved();
    job.done.complete();
    return true;
  }

  void close() {
    _closed = true;
    while (_waiting.isNotEmpty) {
      final job = _waiting.removeFirst();
      job.onRemoved();
      job.done.complete();
    }
  }
}
