import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/file_replacement.dart';
import 'package:netpouch/features/workspace/downloads_view_model.dart';
import 'package:netpouch/platform/windows_file_replacement.dart';

import 'subscription_update_save_test.dart'
    show UpdateHarness, updatedVersion, RetryCopiesStore;
import '../../platform/windows_file_replacement_test.dart'
    show ReplacementNativeStub;

Future<bool> overwrite(
  UpdateHarness h, {
  Future<bool> Function(ReplacementApproval, bool)? confirm,
}) => h.model.saveUpdateAs(
  h.subscription,
  latest: h.server.metadata,
  peer: h.source,
  isCurrent: () => true,
  overwrite: true,
  confirmOverwrite: confirm ?? (_, _) async => true,
);

void main() {
  test('覆盖后基线保存失败留下的接收断点，重启完成登记后被清理而不再复活', () async {
    late RetryCopiesStore copies;
    final native = ReplacementNativeStub();
    final h = await UpdateHarness.start(
      replacements: WindowsFileReplacement(native: native),
      wrapCopies: (store) => copies = RetryCopiesStore(store),
    );
    try {
      copies.fail = true;
      expect(await overwrite(h), false);
      expect(native.replacements, 1);
      expect((await h.checkpoints.load()).single.readyToSave, true);
      expect(await h.oldFile.readAsString(), 'abc');
      h.wrapCopies = null;
      await h.restart();
      expect(await h.model.saveUpdateAs(h.subscription), true);
      expect(await h.checkpoints.load(), isEmpty);
      await h.restart();
      expect(h.subscription.file.version, updatedVersion);
      expect(h.model.state(h.subscription)!.phase, DownloadPhase.completed);
      expect(native.replacements, 1);
    } finally {
      await h.close();
    }
  });
  test('原生提交后立即暂停，重启只完成登记，既不删除备份也不重复覆盖', () async {
    final native = ReplacementNativeStub();
    final h = await UpdateHarness.start(
      replacements: WindowsFileReplacement(native: native),
    );
    try {
      final oldVersion = h.subscription.file.version;
      native.afterReplace = () => h.model.pauseUpdate(h.subscription);
      expect(await overwrite(h), false);
      expect(h.subscription.file.version, oldVersion);
      expect(await h.oldFile.readAsString(), 'abc');
      final plan = h.model.updateTask(h.subscription)!.replacement!;
      expect(await File(plan.backup).readAsString(), '用户修改过的本地内容');
      await h.restart();
      native.afterReplace = null;
      await h.server.close();
      expect(await h.model.saveUpdateAs(h.subscription), true);
      expect(native.replacements, 1);
      expect(h.subscription.file.version, updatedVersion);
    } finally {
      await h.close();
    }
  });
  test('暂停覆盖传输后重启续传，必须重新确认当前本地内容', () async {
    final native = ReplacementNativeStub();
    final h = await UpdateHarness.start(
      replacements: WindowsFileReplacement(native: native),
    );
    final release = Completer<void>();
    final ranges = <String?>[];
    var confirmations = 0;
    try {
      h.server.onContent = (request) async {
        final response = request.response;
        response.bufferOutput = false;
        final range = request.headers.value(HttpHeaders.rangeHeader);
        ranges.add(range);
        h.server.headers(response);
        try {
          if (range == null) {
            response.add([97]);
            await response.flush();
            await release.future;
            response.add([98, 99]);
          } else {
            response.statusCode = 206;
            response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 1-2/3');
            response.add([98, 99]);
          }
          await response.close();
        } on IOException {
          /* 暂停断开首次响应。 */
        }
      };
      var paused = false;
      void changed() {
        if (!paused && h.model.updateState(h.subscription)?.received == 1) {
          paused = true;
          h.model.pauseUpdate(h.subscription);
        }
      }

      h.model.addListener(changed);
      Future<bool> confirm(ReplacementApproval approval, bool modified) async {
        confirmations++;
        return true;
      }

      expect(await overwrite(h, confirm: confirm), false);
      h.model.removeListener(changed);
      expect(native.replacements, 0);
      await h.restart();
      await h.oldFile.writeAsString('重启后新增的本地修改');
      expect(await overwrite(h, confirm: confirm), true);
      expect(confirmations, 2);
      expect(ranges, [null, 'bytes=1-']);
      expect(
        await File(h.model.replacementBackupPath(h.subscription)!)
            .readAsString(),
        '重启后新增的本地修改',
      );
    } finally {
      if (!release.isCompleted) release.complete();
      await h.close();
    }
  });
  test('确认本地修改后覆盖原路径，提交后登记并保留备份及恢复说明', () async {
    final h = await UpdateHarness.start();
    try {
      final previous = h.subscription;
      expect(
        await overwrite(
          h,
          confirm: (approval, modified) async {
            expect(modified, true);
            expect(approval.path, h.oldFile.absolute.path);
            expect(h.server.contentRequests, 0);
            return true;
          },
        ),
        true,
      );
      expect(await h.oldFile.readAsString(), 'abc');
      expect(h.subscription.file.version, updatedVersion);
      expect(h.subscription.createdAt, previous.createdAt);
      final backup = h.model.replacementBackupPath(previous)!;
      expect(await File(backup).readAsString(), '用户修改过的本地内容');
      expect(
        await File('${File(backup).parent.path}/replacement.json').exists(),
        true,
      );
      expect(h.picker.calls, 0);
      expect(h.model.state(h.subscription)!.path, h.oldFile.absolute.path);
      await h.restart();
      expect(h.model.localCopyPath(h.subscription), h.oldFile.absolute.path);
      expect(await File(backup).readAsString(), '用户修改过的本地内容');
    } finally {
      await h.close();
    }
  });

  test('拒绝确认不接收内容，确认窗口期间退出后迟到同意也不能覆盖', () async {
    final h = await UpdateHarness.start();
    final gate = Completer<bool>();
    final entered = Completer<void>();
    try {
      expect(await overwrite(h, confirm: (_, _) async => false), false);
      expect(h.server.contentRequests, 0);
      expect(h.updates.find(h.subscription.key), isNull);
      final waiting = overwrite(
        h,
        confirm: (_, _) {
          entered.complete();
          return gate.future;
        },
      );
      await entered.future;
      await h.model.close();
      gate.complete(true);
      expect(await waiting, false);
      expect(h.server.contentRequests, 0);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
    } finally {
      if (!gate.isCompleted) gate.complete(false);
      await h.close();
    }
  });

  test('确认后再次修改本地文件时拒绝替换，完整新版保留供重新确认后离线覆盖', () async {
    final h = await UpdateHarness.start();
    final native = ReplacementNativeStub();
    try {
      // 换成可观察原生调用的服务，仍使用同一持久数据重新打开模型。
      h.replacements = WindowsFileReplacement(native: native);
      await h.restart();
      h.server.onContent = (request) async {
        await h.oldFile.writeAsString('确认后又编辑的内容');
        h.server.headers(request.response);
        request.response.add([97, 98, 99]);
        await request.response.close();
      };
      expect(await overwrite(h), false);
      expect(native.replacements, 0);
      expect(h.model.updateState(h.subscription)!.error, contains('未覆盖'));
      final task = h.model.updateTask(h.subscription)!;
      expect(await File(task.destination).readAsString(), 'abc');
      expect(await h.oldFile.readAsString(), '确认后又编辑的内容');
      await h.server.close();
      expect(await overwrite(h), true);
      expect(native.replacements, 1);
      expect(await File(task.replacement!.backup).readAsString(), '确认后又编辑的内容');
      expect(h.server.contentRequests, 1);
    } finally {
      await h.close();
    }
  });

  test('真实替换已成功但订阅写盘失败，重启后离线只完成登记，不重复确认或替换', () async {
    final native = ReplacementNativeStub();
    final h = await UpdateHarness.start(
      replacements: WindowsFileReplacement(native: native),
    );
    try {
      final oldVersion = h.subscription.file.version;
      h.subscriptionStore.fail = true;
      expect(await overwrite(h), false);
      expect(native.replacements, 1);
      expect(h.subscription.file.version, oldVersion);
      expect(await h.oldFile.readAsString(), 'abc');
      final plan = h.model.updateTask(h.subscription)!.replacement!;
      expect(await File(plan.backup).readAsString(), '用户修改过的本地内容');
      await h.restart();
      await h.server.close();
      expect(await h.model.saveUpdateAs(h.subscription), true);
      expect(h.subscription.file.version, updatedVersion);
      expect(native.replacements, 1);
      expect(h.server.contentRequests, 1);
      expect(await File(plan.backup).readAsString(), '用户修改过的本地内容');
    } finally {
      await h.close();
    }
  });

  test('原生替换失败后重启必须重新确认，不沿用记录中的提交意图', () async {
    final native = ReplacementNativeStub()..code = 32;
    final h = await UpdateHarness.start(
      replacements: WindowsFileReplacement(native: native),
    );
    try {
      expect(await overwrite(h), false);
      expect(h.model.updateTask(h.subscription)!.replacement!.started, true);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
      await h.restart();
      native.code = 0;
      // 没有确认回调只能取消本次继续，不能凭持久化意图执行覆盖。
      expect(await h.model.saveUpdateAs(h.subscription), false);
      expect(native.replacements, 1);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
      expect(await overwrite(h), true);
      expect(native.replacements, 2);
    } finally {
      await h.close();
    }
  });

  test('接收期间撤销或重新订阅时不覆盖原文件，也不接受旧任务登记', () async {
    final native = ReplacementNativeStub();
    final h = await UpdateHarness.start(
      replacements: WindowsFileReplacement(native: native),
    );
    try {
      final old = h.subscription;
      h.server.onContent = (request) async {
        await h.subscriptions.remove(old.sourceTerminalId, old.file.shareId);
        await h.subscriptions.add(old);
        h.server.headers(request.response);
        request.response.add([97, 98, 99]);
        await request.response.close();
      };
      expect(await overwrite(h), false);
      expect(native.replacements, 0);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
      expect(h.subscription, same(old));
    } finally {
      await h.close();
    }
  });

  test('覆盖后目标被用户编辑，登记重试不再次覆盖，取消保留目标和旧备份', () async {
    final h = await UpdateHarness.start();
    try {
      h.subscriptionStore.fail = true;
      expect(await overwrite(h), false);
      final plan = h.model.updateTask(h.subscription)!.replacement!;
      await h.oldFile.writeAsString('覆盖后再次编辑');
      await h.restart();
      expect(await overwrite(h), false);
      expect(h.model.updateState(h.subscription)!.error, contains('目标已变化'));
      await h.model.cancelUpdate(h.subscription);
      expect(await h.oldFile.readAsString(), '覆盖后再次编辑');
      expect(await File(plan.backup).readAsString(), '用户修改过的本地内容');
      expect(h.model.hasPendingUpdate(h.subscription), false);
    } finally {
      await h.close();
    }
  });

  test('1177 后恢复原位置失败，重启可先恢复旧文件再重新确认覆盖', () async {
    final native = ReplacementNativeStub()
      ..code = 1177
      ..moveOld = true
      ..failRestore = true;
    final h = await UpdateHarness.start(
      replacements: WindowsFileReplacement(native: native),
    );
    try {
      expect(await overwrite(h), false);
      final task = h.model.updateTask(h.subscription)!;
      expect(await h.oldFile.exists(), false);
      expect(await File(task.replacement!.backup).readAsString(), '用户修改过的本地内容');
      await h.restart();
      native
        ..code = 0
        ..moveOld = false
        ..failRestore = false;
      expect(await h.model.saveUpdateAs(h.subscription), false);
      expect(await h.oldFile.readAsString(), '用户修改过的本地内容');
      expect(h.model.updateState(h.subscription)!.error, contains('重新确认'));
      expect(await overwrite(h), true);
      expect(await h.oldFile.readAsString(), 'abc');
    } finally {
      await h.close();
    }
  });
}
