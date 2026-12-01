import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';

const original = SharedFile(
  name: '旧文件.txt',
  path: 'C:/旧文件.txt',
  referenceKey: '旧引用',
  sizeBytes: 8,
);

void main() {
  late Directory directory;
  late File document;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-migration-');
    document = File('${directory.path}/shared_files.json');
  });
  tearDown(() => directory.delete(recursive: true));

  Future<void> legacy() => document.writeAsString(
    jsonEncode({
      'version': 1,
      'files': [
        {
          'name': original.name,
          'path': original.path,
          'referenceKey': original.referenceKey,
          'sizeBytes': original.sizeBytes,
        },
      ],
    }),
  );
  SharedFilesRepository repository() =>
      SharedFilesRepository(store: SharedFilesJsonStore(document));

  test('旧版清单升级后共享 ID 与版本持久保存，重复添加和重启不换号', () async {
    await legacy();
    final first = repository();
    await first.restore();
    final saved = first.files.single;
    expect(TerminalIdentity.isValidId(saved.shareId!), true);
    expect(TerminalIdentity.isValidId(saved.version!), true);
    expect(jsonDecode(await document.readAsString())['version'], 3);
    await first.addAll([original]);
    final second = repository();
    await second.restore();
    expect(second.files.single.shareId, saved.shareId);
    expect(second.files.single.version, saved.version);
    expect(second.files.single.path, original.path);
  });

  test('升级写入失败保留旧文件和内存，解除故障后可以重试', () async {
    await legacy();
    final before = await document.readAsString();
    final blocker = await Directory('${document.path}.tmp').create();
    final shared = repository();
    await expectLater(shared.restore(), throwsA(isA<FileSystemException>()));
    expect(shared.files, isEmpty);
    expect(await document.readAsString(), before);
    await blocker.delete();
    await shared.restore();
    expect(shared.files.single.shareId, isNotNull);
  });

  test('停止共享再加入相同文件会生成新身份，不复用已撤销 ID', () async {
    final shared = repository();
    await shared.addAll([original]);
    final before = shared.files.single.shareId;
    await shared.remove(original);
    await shared.addAll([original]);
    expect(shared.files.single.shareId, isNot(before));
  });

  test('新版记录身份损坏或重复时拒绝恢复，不覆盖原文件', () async {
    final entry = original.identified();
    final store = SharedFilesJsonStore(document);
    await store.save([entry]);
    final valid =
        jsonDecode(await document.readAsString()) as Map<String, dynamic>;
    for (final duplicate in [false, true]) {
      final data = jsonDecode(jsonEncode(valid)) as Map<String, dynamic>;
      final files = data['files'] as List;
      if (duplicate) {
        files.add({...files.single as Map, 'referenceKey': '另一个引用'});
      } else {
        (files.single as Map)['shareId'] = '无效 ID';
      }
      final contents = jsonEncode(data);
      await document.writeAsString(contents);
      await expectLater(repository().restore(), throwsFormatException);
      expect(await document.readAsString(), contents);
    }
  });
}
