import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/core/sharing/shared_source_inspector.dart';
import 'package:netpouch/core/sharing/source_file_inspector.dart';

import 'source_file_inspector_test.dart' show source, MemorySourceAccess, issue;

void main() {
  test('仅按已登记 ID 解析源文件，未知 ID 不访问文件系统', () async {
    final repository = SharedFilesRepository();
    await repository.addAll([source]);
    final access = MemorySourceAccess([97, 98, 99]);
    final inspector = SharedSourceInspector(
      repository: repository,
      inspector: SourceFileInspector(access: access),
    );
    await expectLater(
      inspector.inspect(source.path),
      throwsA(issue(SourceFileIssue.notShared)),
    );
    expect(access.probes, 0);
    final registered = repository.files.single;
    final snapshot = await inspector.inspect(registered.shareId!);
    expect(snapshot.source, same(registered));
    expect(registered.version, snapshot.source.version);
  });

  test('检查期间撤销或重新加入同一登记对象，旧结果均失效', () async {
    for (final readd in [false, true]) {
      final repository = SharedFilesRepository();
      await repository.addAll([source]);
      final file = repository.files.single;
      final oldToken = repository.registrationToken(file.shareId!);
      final started = Completer<void>();
      final continuing = Completer<void>();
      final access = MemorySourceAccess([97, 98, 99])
        ..onRead = () async {
          if (!started.isCompleted) started.complete();
          await continuing.future;
        };
      final inspector = SharedSourceInspector(
        repository: repository,
        inspector: SourceFileInspector(access: access),
      );
      final checking = inspector.inspect(file.shareId!);
      final expectation = expectLater(
        checking,
        throwsA(issue(SourceFileIssue.notShared)),
      );
      await started.future;
      await repository.remove(file);
      if (readd) await repository.addAll([file]);
      expect(
        repository.registrationToken(file.shareId!),
        isNot(same(oldToken)),
      );
      continuing.complete();
      await expectation;
      expect(access.closes, 1);
    }
  });
}
