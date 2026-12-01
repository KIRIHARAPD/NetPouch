import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/platform/local_download_target.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-save-target-');
  });
  tearDown(() => directory.delete(recursive: true));

  test('已有目标拒绝创建，旧文件不改变', () async {
    final target = await File('${directory.path}/旧文件.txt')
        .writeAsString('保留内容');
    await expectLater(
      LocalDownloadTargetFactory().create(target.path),
      throwsA(isA<DownloadException>()),
    );
    expect(await target.readAsString(), '保留内容');
    expect(directory.listSync(), hasLength(1));
  });

  test('下载期间目标被其他程序创建，提交拒绝覆盖且可清理临时文件', () async {
    final file = File('${directory.path}/竞争目标.txt');
    final target = await LocalDownloadTargetFactory().create(file.path);
    await target.write([1, 2, 3]);
    await file.writeAsString('其他程序的数据');
    await expectLater(
      target.commit(checkCancelled: () {}),
      throwsA(isA<DownloadException>()),
    );
    await target.abort();
    expect(await file.readAsString(), '其他程序的数据');
    expect(directory.listSync(), hasLength(1));
  });

  test('提交前取消清理本次临时内容，不生成目标', () async {
    final file = File('${directory.path}/取消.txt');
    final target = await LocalDownloadTargetFactory().create(file.path);
    await target.write([1, 2, 3]);
    final cancellation = TransferCancellation()..cancel();
    await expectLater(
      target.commit(checkCancelled: cancellation.check),
      throwsA(isA<DownloadException>()),
    );
    await target.abort();
    expect(await file.exists(), false);
    expect(directory.listSync(), isEmpty);
  });
}
