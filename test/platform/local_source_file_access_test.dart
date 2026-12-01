import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/sharing/source_file_inspector.dart';
import 'package:netpouch/platform/local_source_file_access.dart';

import '../core/sharing/source_file_inspector_test.dart' show abcHash, issue;

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-source-');
  });
  tearDown(() => directory.delete(recursive: true));
  SharedFile reference(File file) => SharedFile(
    name: '原文件.txt',
    path: file.path,
    referenceKey: file.path,
    sizeBytes: 0,
  );

  test('真实文件只读检查后内容不变，句柄释放后可删除', () async {
    final file = await File('${directory.path}/原文件.txt').writeAsString('abc');
    final result = await SourceFileInspector(access: LocalSourceFileAccess())
        .inspect(reference(file));
    expect(result.contentVersion.sha256Hex, abcHash);
    expect(result.contentVersion.sizeBytes, 3);
    expect(await file.readAsString(), 'abc');
    await file.delete();
    expect(await file.exists(), false);
  });

  test('同长度且修改时间相同的不同内容仍得到不同内容版本', () async {
    final file = await File('${directory.path}/原文件.txt').writeAsString('abc');
    final inspector = SourceFileInspector(access: LocalSourceFileAccess());
    final before = await inspector.inspect(reference(file));
    await file.writeAsString('abd');
    await file.setLastModified(before.stamp.modifiedAt);
    final after = await inspector.inspect(reference(file));
    expect(after.contentVersion.sizeBytes, before.contentVersion.sizeBytes);
    expect(after.stamp.modifiedAt, before.stamp.modifiedAt);
    expect(after.contentVersion, isNot(before.contentVersion));
  });

  test('超过默认块大小的二进制文件使用完整字节计算摘要', () async {
    final bytes = List.generate(257 * 1024, (index) => index & 255);
    final file = await File('${directory.path}/数据.bin').writeAsBytes(bytes);
    final result = await SourceFileInspector(access: LocalSourceFileAccess())
        .inspect(reference(file));
    expect(result.contentVersion.sha256Hex, sha256.convert(bytes).toString());
    expect(result.contentVersion.sizeBytes, bytes.length);
  });

  test('文件删除或路径替换为目录时返回明确中文分类，不返回旧资料', () async {
    final file = await File('${directory.path}/原文件.txt').writeAsString('abc');
    final original = reference(file);
    final inspector = SourceFileInspector(access: LocalSourceFileAccess());
    await file.delete();
    await expectLater(
      inspector.inspect(original),
      throwsA(issue(SourceFileIssue.unavailable)),
    );
    await Directory(file.path).create();
    await expectLater(
      inspector.inspect(original),
      throwsA(issue(SourceFileIssue.notRegularFile)),
    );
    expect(
      const SourceFileInspectionException(SourceFileIssue.unavailable)
          .toString(),
      isNot(contains(directory.path)),
    );
  });
}
