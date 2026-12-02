import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;
import 'package:netpouch/core/models/file_replacement.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/platform/windows_file_replacement.dart';

FileContentVersion contentOf(String text) => FileContentVersion(
  sizeBytes: utf8.encode(text).length,
  sha256Hex: sha256.convert(utf8.encode(text)).toString(),
);

/// 注入系统文档中的 1177 部分失败，实际恢复仍使用不覆盖式 Windows 移动。
class ReplacementNativeStub implements ReplacementNative {
  final actual = WindowsReplacementNative();
  int code = 0;
  int replacements = 0;
  int restores = 0;
  bool moveOld = false;
  bool createOtherTarget = false;
  bool failRestore = false;
  Future<void> Function()? beforeReplace;
  void Function()? afterReplace;
  @override
  Future<int> replace(String target, String incoming, String backup) async {
    replacements++;
    await beforeReplace?.call();
    if (code == 0) {
      final result = await actual.replace(target, incoming, backup);
      afterReplace?.call();
      return result;
    }
    if (moveOld) await File(target).rename(backup);
    if (createOtherTarget) await File(target).writeAsString('其他程序的新文件');
    return code;
  }

  @override
  Future<int> restore(String backup, String target) async {
    restores++;
    return failRestore ? 32 : actual.restore(backup, target);
  }
}

void main() {
  late Directory directory;
  late File target;
  late ReplacementNativeStub native;
  late WindowsFileReplacement service;
  late ReplacementApproval approval;
  late FileReplacement plan;
  final incoming = contentOf('新版内容');
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-replacement-');
    target = await File('${directory.path}/原位置.txt').writeAsString('用户本地修改');
    native = ReplacementNativeStub();
    service = WindowsFileReplacement(native: native);
    approval = await service.inspect(target.path, TransferCancellation());
    plan = (await service.prepare(
      approval,
      TransferCancellation(),
    )).beginning(approval);
    await File(plan.incoming).writeAsString('新版内容');
  });
  tearDown(() => directory.delete(recursive: true));
  Future<DownloadReceipt> replace({
    ReplacementApproval? confirmed,
    TransferCancellation? token,
    void Function()? checkCurrent,
  }) => service.replace(
    plan,
    incoming,
    confirmed ?? approval,
    token ?? TransferCancellation(),
    checkCurrent: checkCurrent ?? () {},
  );

  test('真实 Windows 替换原位置，保留本地修改备份，再次识别完成不重复覆盖', () async {
    final receipt = await replace();
    expect(receipt.path, File(target.path).absolute.path);
    expect(await target.readAsString(), '新版内容');
    expect(await File(plan.backup).readAsString(), '用户本地修改');
    expect(await File(plan.incoming).exists(), false);
    expect(
      (await service.installed(plan, incoming, TransferCancellation()))!.path,
      receipt.path,
    );
    await replace();
    expect(native.replacements, 1);
    await service.discardEmpty(plan);
    expect(await File(plan.backup).exists(), true);
  });

  test('真实 Windows 句柄阻止删除时替换失败，释放占用后可重试', () async {
    final opened = using(
      (arena) => win32.CreateFile(
        win32.PCWSTR(target.path.toNativeUtf16(allocator: arena)),
        win32.GENERIC_READ,
        win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE,
        null,
        win32.OPEN_EXISTING,
        win32.FILE_ATTRIBUTE_NORMAL,
        null,
      ),
    );
    expect(opened.value, isNot(win32.INVALID_HANDLE_VALUE));
    try {
      await expectLater(replace(), throwsA(isA<DownloadException>()));
      expect(await target.readAsString(), '用户本地修改');
      expect(await File(plan.incoming).readAsString(), '新版内容');
    } finally {
      win32.CloseHandle(opened.value);
    }
    await replace();
    expect(await File(plan.backup).readAsString(), '用户本地修改');
  });

  test('最终检查与系统调用之间的并发编辑仍保留在备份，不自动清理这些字节', () async {
    native.beforeReplace = () => target.writeAsString('最后窗口内的本地编辑');
    await replace();
    expect(await target.readAsString(), '新版内容');
    expect(await File(plan.backup).readAsString(), '最后窗口内的本地编辑');
    await service.discardEmpty(plan);
    expect(await File(plan.backup).readAsString(), '最后窗口内的本地编辑');
  });

  test('确认后同长度同修改时间的变化拒绝覆盖，不信任旧元数据', () async {
    final oldTime = await target.lastModified();
    final before = await target.readAsBytes();
    await target.writeAsBytes(before.map((b) => b ^ 1).toList());
    await target.setLastModified(oldTime);
    await expectLater(replace(), throwsA(isA<DownloadException>()));
    expect(native.replacements, 0);
    expect(await target.readAsBytes(), isNot(before));
    expect(await File(plan.incoming).readAsString(), '新版内容');
  });

  test('新版内容改变、目标删除或变成目录时拒绝覆盖且不创建目标', () async {
    await File(plan.incoming).writeAsString('损坏内容');
    await expectLater(replace(), throwsA(isA<DownloadException>()));
    await File(plan.incoming).writeAsString('新版内容');
    await target.delete();
    await expectLater(replace(), throwsA(isA<DownloadException>()));
    expect(await target.exists(), false);
    await Directory(target.path).create();
    await expectLater(replace(), throwsA(isA<DownloadException>()));
    expect(await Directory(target.path).exists(), true);
    expect(native.replacements, 0);
  });

  test('目录归属标记损坏时不执行替换或清理', () async {
    await File('${plan.directory}/owner').writeAsString('其他目录');
    await expectLater(replace(), throwsA(isA<DownloadException>()));
    await service.discardEmpty(plan);
    expect(await target.readAsString(), '用户本地修改');
    expect(await File(plan.incoming).readAsString(), '新版内容');
    expect(native.replacements, 0);
  });

  test('占用或权限等普通原生失败保留原文件与完整新版', () async {
    for (final code in [32, 5, 1175, 1176]) {
      native.code = code;
      await expectLater(replace(), throwsA(isA<DownloadException>()));
      expect(await target.readAsString(), '用户本地修改');
      expect(await File(plan.incoming).readAsString(), '新版内容');
      expect(await File(plan.backup).exists(), false);
    }
  });

  test('1177 部分失败把旧文件移到备份后，恢复原位置且完整新版可重试', () async {
    native
      ..code = 1177
      ..moveOld = true;
    await expectLater(replace(), throwsA(isA<DownloadException>()));
    expect(await target.readAsString(), '用户本地修改');
    expect(await File(plan.incoming).readAsString(), '新版内容');
    expect(native.restores, 1);
    native
      ..code = 0
      ..moveOld = false;
    expect((await replace()).sha256Hex, incoming.sha256Hex);
    expect(await File(plan.backup).readAsString(), '用户本地修改');
  });

  test('恢复失败保留备份，目标出现其他文件时不覆盖它', () async {
    native
      ..code = 1177
      ..moveOld = true
      ..failRestore = true;
    await expectLater(
      replace(),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.message,
          '备份提示',
          contains(plan.backup),
        ),
      ),
    );
    expect(await target.exists(), false);
    expect(await File(plan.backup).readAsString(), '用户本地修改');
    await target.writeAsString('其他程序的新文件');
    native.failRestore = false;
    await expectLater(replace(), throwsA(isA<DownloadException>()));
    expect(await target.readAsString(), '其他程序的新文件');
    expect(await File(plan.backup).readAsString(), '用户本地修改');
  });

  test('重启模拟恢复提交中断状态，只恢复缺失的旧文件且不沿用覆盖许可', () async {
    await target.rename(plan.backup);
    final restored = FileReplacement.fromJson(plan.toJson());
    await expectLater(
      service.replace(
        restored,
        incoming,
        null,
        TransferCancellation(),
        checkCurrent: () {},
      ),
      throwsA(
        isA<DownloadException>().having(
          (e) => e.message,
          '重新确认',
          contains('重新确认'),
        ),
      ),
    );
    expect(await target.readAsString(), '用户本地修改');
    expect(native.replacements, 0);
    await expectLater(
      service.replace(
        restored,
        incoming,
        null,
        TransferCancellation(),
        checkCurrent: () {},
      ),
      throwsA(isA<DownloadException>()),
    );
    expect(native.replacements, 0);
  });

  test('目标摘要碰巧等于新版也不能冒充已覆盖，覆盖后用户修改不得被重试覆盖', () async {
    await target.writeAsString('新版内容');
    expect(
      await service.installed(plan, incoming, TransferCancellation()),
      isNull,
    );
    await target.writeAsString('用户本地修改');
    approval = await service.inspect(target.path, TransferCancellation());
    plan = plan.beginning(approval);
    await replace();
    await target.writeAsString('覆盖后的本地编辑');
    await expectLater(replace(), throwsA(isA<DownloadException>()));
    expect(await target.readAsString(), '覆盖后的本地编辑');
    expect(await File(plan.backup).readAsString(), '用户本地修改');
    expect(native.replacements, 1);
  });

  test('取消及提交前登记失效都不调用原生替换', () async {
    await expectLater(
      replace(token: TransferCancellation()..cancel()),
      throwsA(isA<DownloadException>()),
    );
    await expectLater(
      replace(checkCurrent: () => throw const DownloadException('订阅已撤销')),
      throwsA(isA<DownloadException>()),
    );
    expect(native.replacements, 0);
    expect(await target.readAsString(), '用户本地修改');
  });
}
