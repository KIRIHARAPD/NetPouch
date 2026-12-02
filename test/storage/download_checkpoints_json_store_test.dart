import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/transfer/download_checkpoint.dart';
import 'package:netpouch/core/transfer/download_storage_error.dart';
import 'package:netpouch/storage/download_checkpoints_json_store.dart';

import '../core/transfer/file_download_test.dart'
    show terminalId, shareId, version, abcDigest;

DownloadCheckpoint checkpoint({String id = terminalId}) => DownloadCheckpoint(
  terminalId: id,
  shareId: shareId,
  version: version,
  destination: 'C:/接收/文件.txt',
  received: 1,
  total: 3,
  sha256Hex: abcDigest,
  prefixSha256:
      'ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb',
  temporaryId: terminalId,
  parentPath: 'C:/接收',
);

void main() {
  late Directory directory;
  late DownloadCheckpointsJsonStore store;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'netpouch-checkpoint-store-',
    );
    store = DownloadCheckpointsJsonStore(
      File('${directory.path}/download_checkpoints.json'),
    );
  });
  tearDown(() => directory.delete(recursive: true));

  test('首次读取不创建文件，保存后完整恢复中文路径及内容身份', () async {
    expect(await store.load(), isEmpty);
    expect(await store.file.exists(), false);
    final record = checkpoint();
    await store.save([record]);
    expect((await store.load()).single.toJson(), record.toJson());
    await store.save([]);
    expect(await store.load(), isEmpty);
  });

  test('旧版检查点默认使用完整前缀摘要，保存时升级格式并保留原字段', () async {
    final old = checkpoint().toJson()..remove('prefixAlgorithm');
    await store.file.writeAsString(
      jsonEncode({
        'version': 1,
        'downloads': [old],
      }),
    );
    final record = (await store.load()).single;
    expect(record.prefixAlgorithm, 'sha256');
    expect(record.received, 1);
    await store.save([record]);
    expect((jsonDecode(await store.file.readAsString()) as Map)['version'], 4);
    expect((await store.load()).single.prefixSha256, old['prefixSha256']);
  });

  test('损坏字段、越界偏移和未知版本拒绝恢复且不改写原文件', () async {
    final record = checkpoint().toJson();
    for (final document in [
      {
        'version': 3,
        'downloads': [
          {...record, 'readyToSave': true},
        ],
      },
      {
        'version': 3,
        'downloads': [
          {...record, 'readyToSave': 'true'},
        ],
      },
      {
        'version': 2,
        'downloads': [
          {...record, 'prefixAlgorithm': '未知算法'},
        ],
      },
      {
        'version': 5,
        'downloads': [record],
      },
      {
        'version': 1,
        'downloads': [
          {...record, 'received': 4},
        ],
      },
      {
        'version': 1,
        'downloads': [
          {...record, 'received': -1},
        ],
      },
      {
        'version': 1,
        'downloads': [
          {...record, 'sha256Hex': '摘要无效'},
        ],
      },
      {
        'version': 1,
        'downloads': [
          {...record, 'temporaryId': '../其他文件'},
        ],
      },
      {
        'version': 1,
        'downloads': [
          {...record, 'terminalId': '未知身份'},
        ],
      },
    ]) {
      final text = jsonEncode(document);
      await store.file.writeAsString(text);
      await expectLater(store.load(), throwsFormatException);
      expect(await store.file.readAsString(), text);
    }
  });

  test('重复身份、复用临时文件及超量记录拒绝覆盖旧检查点', () async {
    await store.save([checkpoint()]);
    final before = await store.file.readAsString();
    for (final records in [
      [checkpoint(), checkpoint()],
      [checkpoint(), checkpoint(id: shareId)],
      List.generate(9, (_) => checkpoint()),
    ]) {
      await expectLater(store.save(records), throwsFormatException);
      expect(await store.file.readAsString(), before);
    }
  });

  test('临时文件写入失败保留旧检查点，解除故障可重试', () async {
    await store.save([checkpoint()]);
    final before = await store.file.readAsString();
    final blockingDirectory = await Directory('${store.file.path}.tmp')
        .create();
    await expectLater(
      store.save([]),
      throwsA(
        isA<DownloadStorageException>().having(
          (e) => e.stage,
          '错误阶段',
          DownloadStorageStage.checkpoint,
        ),
      ),
    );
    expect(await store.file.readAsString(), before);
    await blockingDirectory.delete();
    await store.save([]);
    expect(await store.load(), isEmpty);
  });

  test('检查点文件超出大小上限时停止读取', () async {
    await store.file.writeAsBytes(
      List.filled(DownloadCheckpointsJsonStore.maxBytes + 1, 32),
    );
    await expectLater(store.load(), throwsFormatException);
  });
}
