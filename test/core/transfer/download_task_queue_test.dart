import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/transfer/download_task_queue.dart';

void main() {
  test('执行项异常会释放运行槽，等待任务仍按顺序开始', () async {
    final queue = DownloadTaskQueue();
    final first = queue.submit(('来源', '一'), () async {
      throw StateError('模拟执行失败');
    }, onRemoved: () {});
    var secondRan = false;
    final second = queue.submit(('来源', '二'), () async {
      secondRan = true;
    }, onRemoved: () {});
    await expectLater(first.done, throwsStateError);
    await second.done;
    expect(secondRan, true);
    expect(queue.busy, false);
  });

  test('完成监听器提交新任务不能越过已有等待项', () async {
    final queue = DownloadTaskQueue();
    final gate = Completer<void>();
    final secondGate = Completer<void>();
    final order = <int>[];
    final first = queue.submit(('来源', '一'), () async {
      order.add(1);
      await gate.future;
    }, onRemoved: () {});
    final second = queue.submit(('来源', '二'), () async {
      order.add(2);
      await secondGate.future;
    }, onRemoved: () {});
    final third = first.done.then(
      (_) => queue.submit(('来源', '三'), () async {
        order.add(3);
      }, onRemoved: () {}),
    );
    gate.complete();
    final ticket = await third;
    expect(order, [1, 2]);
    secondGate.complete();
    await Future.wait([second.done, ticket.done]);
    expect(order, [1, 2, 3]);
    queue.close();
    expect(
      queue.submit(('来源', '四'), () async {
        fail('关闭后不能执行新任务');
      }, onRemoved: () {}).admission,
      DownloadAdmission.closed,
    );
  });
}
