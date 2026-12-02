import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/local_copy.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/ports/local_copies_store.dart';
import 'package:netpouch/core/sharing/source_file_inspector.dart';
import 'package:netpouch/core/transfer/download_models.dart';
import 'package:netpouch/core/transfer/local_copies_repository.dart';
import 'package:netpouch/core/transfer/local_copy_inspector.dart';
import 'package:netpouch/platform/local_source_file_access.dart';
import 'package:netpouch/storage/local_copies_json_store.dart';

import '../sharing/source_file_inspector_test.dart'
    show MemorySourceAccess, stamp;
import 'file_download_test.dart' show terminalId, shareId, version, abcDigest;

/// 保存闸门用于确认写盘失败不会发布新基线，也不会阻塞之后的保存。
class CopyStoreStub implements LocalCopiesStore {
  List<LocalCopy> copies = [];
  bool failSave = false;
  Completer<void>? gate;
  @override
  Future<List<LocalCopy>> load() async => [...copies];
  @override
  Future<void> save(List<LocalCopy> next) async {
    await gate?.future;
    if (failSave) throw const FileSystemException('模拟基线保存失败');
    copies = [...next];
  }
}

LocalCopy copyAt(String path) => LocalCopy(
  terminalId: terminalId,
  shareId: shareId,
  version: version,
  path: path,
  sizeBytes: 3,
  sha256Hex: abcDigest,
);
DownloadReceipt receiptAt(String path) => copyAt(path).receipt;
const copyKey = (terminalId, shareId, version);

void main() {
  late Directory directory;
  late File file;
  late LocalCopyInspector inspector;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('netpouch-local-copy-');
    file = await File('${directory.path}/已接收.txt').writeAsString('abc');
    inspector = LocalCopyInspector(
      SourceFileInspector(access: LocalSourceFileAccess()),
    );
  });
  tearDown(() => directory.delete(recursive: true));

  test('实际内容一致、同长度同修改时间修改、恢复原内容均只读检查', () async {
    final copy = copyAt(file.path);
    final modified = await file.lastModified();
    Future<LocalCopyStatus> check() =>
        inspector.check(copy, SourceInspectionCancellation());
    expect(await check(), LocalCopyStatus.unchanged);
    await file.writeAsString('abd');
    await file.setLastModified(modified);
    expect(await file.length(), copy.sizeBytes);
    expect(await file.lastModified(), modified);
    expect(await check(), LocalCopyStatus.modified);
    expect(await file.readAsString(), 'abd');
    expect(copy.sha256Hex, abcDigest);
    await file.writeAsString('abc');
    expect(await check(), LocalCopyStatus.unchanged);
  });

  test('删除、目录替换和恢复普通文件有明确结果，不创建或修改目标', () async {
    final copy = copyAt(file.path);
    await file.delete();
    expect(
      await inspector.check(copy, SourceInspectionCancellation()),
      LocalCopyStatus.missing,
    );
    expect(await file.exists(), false);
    await Directory(file.path).create();
    expect(
      await inspector.check(copy, SourceInspectionCancellation()),
      LocalCopyStatus.unavailable,
    );
    expect(await Directory(file.path).exists(), true);
    await Directory(file.path).delete();
    await file.writeAsString('abcd');
    expect(
      await inspector.check(copy, SourceInspectionCancellation()),
      LocalCopyStatus.modified,
    );
    expect(await file.readAsString(), 'abcd');
  });

  test('检查期间元数据变化不会给出内容一致结论，且释放读取句柄', () async {
    final access = MemorySourceAccess([97, 98, 99])
      ..onProbe = (count) => stamp(3, second: count >= 3 ? 1 : 0);
    expect(
      await LocalCopyInspector(SourceFileInspector(access: access))
          .check(copyAt(file.path), SourceInspectionCancellation()),
      LocalCopyStatus.changedDuringRead,
    );
    expect(access.closes, 1);
  });

  test('读取期间取消检查会释放句柄，不把取消当作内容一致', () async {
    final token = SourceInspectionCancellation();
    final access = MemorySourceAccess([97, 98, 99])
      ..onRead = () async => token.cancel();
    await expectLater(
      LocalCopyInspector(SourceFileInspector(access: access))
          .check(copyAt(file.path), token),
      throwsA(isA<SourceFileInspectionException>()),
    );
    expect(access.closes, 1);
  });

  test('存在但读取被拒绝的文件显示无法检查，不宣称已删除或内容一致', () async {
    final access = MemorySourceAccess([97, 98, 99])
      ..onOpen = () async {
        throw const SourceFileInspectionException(
          SourceFileIssue.unavailable,
          cause: FileSystemException('模拟权限不足', '', OSError('模拟拒绝读取', 5)),
        );
      };
    expect(
      await LocalCopyInspector(SourceFileInspector(access: access))
          .check(copyAt(file.path), SourceInspectionCancellation()),
      LocalCopyStatus.unavailable,
    );
    expect(await file.readAsString(), 'abc');
  });

  test('串行保存先持久化再发布，失败后仍可重新保存', () async {
    final store = CopyStoreStub();
    final repo = LocalCopiesRepository(store);
    await repo.restore();
    store.gate = Completer<void>();
    final pending = repo.record(copyKey, receiptAt(file.path));
    await Future<void>.delayed(Duration.zero);
    expect(repo.latest(terminalId, shareId, version), isNull);
    store.failSave = true;
    final failed = expectLater(pending, throwsA(isA<FileSystemException>()));
    store.gate!.complete();
    await failed;
    expect(repo.latest(terminalId, shareId, version), isNull);
    store.failSave = false;
    store.gate = null;
    await repo.record(copyKey, receiptAt(file.path));
    expect(repo.latest(terminalId, shareId, version)!.sha256Hex, abcDigest);
  });

  test('同版本多路径基线独立保留，重复路径更新后成为最近副本', () async {
    final store = CopyStoreStub();
    final repo = LocalCopiesRepository(store);
    await repo.restore();
    final other = '${directory.path}/另存.txt';
    await Future.wait([
      repo.record(copyKey, receiptAt(file.path)),
      repo.record(copyKey, receiptAt(other)),
    ]);
    expect(store.copies.length, 2);
    expect(repo.latest(terminalId, shareId, version)!.path, other);
    await repo.record(copyKey, receiptAt(file.path));
    expect(store.copies.length, 2);
    expect(repo.latest(terminalId, shareId, version)!.path, file.path);
    expect(repo.latest(shareId, terminalId, version), isNull);
  });

  test('真实基线文件重启恢复接收时摘要，不从已修改文件反向重建', () async {
    final store = LocalCopiesJsonStore(
      File('${directory.path}/data/local_copies.json'),
    );
    final repo = LocalCopiesRepository(store);
    await repo.restore();
    await repo.record(copyKey, receiptAt(file.path));
    await file.writeAsString('abd');
    final restored = LocalCopiesRepository(store);
    await restored.restore();
    final copy = restored.latest(terminalId, shareId, version)!;
    expect(copy.sha256Hex, abcDigest);
    expect(
      await inspector.check(copy, SourceInspectionCancellation()),
      LocalCopyStatus.modified,
    );
    expect(await file.readAsString(), 'abd');
  });

  test('损坏、未知版本、重复记录和非法字段拒绝恢复且不覆盖原记录', () async {
    final storage = File('${directory.path}/copies.json');
    final store = LocalCopiesJsonStore(storage);
    for (final document in [
      '{',
      jsonEncode({'version': 2, 'copies': []}),
      jsonEncode({
        'version': 1,
        'copies': [copyAt(file.path).toJson(), copyAt(file.path).toJson()],
      }),
      jsonEncode({
        'version': 1,
        'copies': [
          {...copyAt(file.path).toJson(), 'path': '../相对路径'},
        ],
      }),
      jsonEncode({
        'version': 1,
        'copies': [
          {...copyAt(file.path).toJson(), 'sizeBytes': -1},
        ],
      }),
      jsonEncode({
        'version': 1,
        'copies': [
          {...copyAt(file.path).toJson(), 'sha256Hex': '无效'},
        ],
      }),
    ]) {
      await storage.writeAsString(document);
      await expectLater(
        LocalCopiesRepository(store).restore(),
        throwsFormatException,
      );
      expect(await storage.readAsString(), document);
    }
  });

  test('基线条数及文件读取大小有上限，拒绝无界清单', () async {
    final storage = File('${directory.path}/copies.json');
    final store = LocalCopiesJsonStore(storage);
    final large = await storage.open(mode: FileMode.write);
    await large.truncate(LocalCopiesJsonStore.maxBytes + 1);
    await large.close();
    await expectLater(store.load(), throwsFormatException);
    final entry = copyAt(file.path).toJson();
    await storage.writeAsString(
      jsonEncode({'version': 1, 'copies': List.filled(10001, entry)}),
    );
    await expectLater(store.load(), throwsFormatException);
    expect(await file.readAsString(), 'abc');
  });
}
