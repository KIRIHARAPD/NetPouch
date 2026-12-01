import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/shared_file.dart';
import 'package:netpouch/core/models/source_file_snapshot.dart';
import 'package:netpouch/core/ports/source_file_access.dart';
import 'package:netpouch/core/sharing/source_file_inspector.dart';

const source = SharedFile(
  name: '原文件.txt',
  path: 'C:/本机私有路径/原文件.txt',
  referenceKey: '仅本机引用',
  sizeBytes: 999,
);
const emptyHash =
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
const abcHash =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

SourceFileStamp stamp(int size, {int second = 0}) => SourceFileStamp(
  sizeBytes: size,
  modifiedAt: DateTime.utc(2026, 12, 1, 0, 0, second),
  changedAt: DateTime.utc(2026),
);

class MemorySourceAccess implements SourceFileAccess, SourceFileReader {
  @override
  Future<void> seek(int offset) async {
    position = offset;
  }

  MemorySourceAccess(this.bytes);
  final List<int> bytes;
  int probes = 0;
  int opens = 0;
  int closes = 0;
  int position = 0;
  final reads = <int>[];
  SourceFileStamp Function(int)? onProbe;
  Future<void> Function()? onRead;
  Future<void> Function()? onOpen;
  Future<void> Function()? onClose;
  Object? closeError;

  @override
  Future<SourceFileStamp> probe(String path) async {
    probes++;
    return onProbe?.call(probes) ?? stamp(bytes.length);
  }

  @override
  Future<SourceFileReader> open(String path) async {
    opens++;
    await onOpen?.call();
    return this;
  }

  @override
  Future<List<int>> read(int maxBytes) async {
    reads.add(maxBytes);
    await onRead?.call();
    final end = math.min(position + maxBytes, bytes.length);
    final result = bytes.sublist(position, end);
    position = end;
    return result;
  }

  @override
  Future<void> close() async {
    closes++;
    await onClose?.call();
    if (closeError != null) throw closeError!;
  }
}

Matcher issue(SourceFileIssue expected) => isA<SourceFileInspectionException>()
    .having((error) => error.issue, '错误分类', expected);

void main() {
  test('空文件与跨块 abc 使用标准 SHA-256 向量，大小取实际读取结果', () async {
    for (final entry in <(List<int>, String)>[
      ([], emptyHash),
      ([97, 98, 99], abcHash),
    ]) {
      final access = MemorySourceAccess(entry.$1);
      final checkedAt = DateTime.utc(2026, 12, 1);
      final result = await SourceFileInspector(
        access: access,
        blockSize: 2,
        clock: () => checkedAt,
      ).inspect(source);
      expect(result.contentVersion.sha256Hex, entry.$2);
      expect(result.contentVersion.sizeBytes, entry.$1.length);
      expect(result.contentVersion.token, 'sha256:${entry.$2}');
      expect(result.source, same(source));
      expect(result.checkedAt, checkedAt);
      expect(access.reads.every((size) => size <= 2), true);
      expect(access.closes, 1);
    }
  });

  test('打开前后或读取后元数据变化均拒绝返回内容版本并关闭句柄', () async {
    for (final changeAt in [2, 3]) {
      final access = MemorySourceAccess([97, 98, 99])
        ..onProbe = (count) => stamp(3, second: count >= changeAt ? 1 : 0);
      await expectLater(
        SourceFileInspector(access: access).inspect(source),
        throwsA(issue(SourceFileIssue.changedDuringRead)),
      );
      expect(access.closes, 1);
    }
  });

  test('提前结束和超出初始长度均拒绝返回摘要，增长文件最多多读一个字节', () async {
    for (final length in [2, 10]) {
      final access = MemorySourceAccess(List.filled(length, 97))
        ..onProbe = (_) => stamp(3);
      await expectLater(
        SourceFileInspector(access: access, blockSize: 2).inspect(source),
        throwsA(issue(SourceFileIssue.changedDuringRead)),
      );
      expect(access.position, lessThanOrEqualTo(4));
      expect(access.closes, 1);
    }
  });

  test('取消前不打开文件，读取或打开期间取消也关闭已获取句柄', () async {
    final before = SourceInspectionCancellation()..cancel();
    final unopened = MemorySourceAccess([]);
    await expectLater(
      SourceFileInspector(access: unopened)
          .inspect(source, cancellation: before),
      throwsA(issue(SourceFileIssue.cancelled)),
    );
    expect(unopened.probes, 0);
    expect(unopened.opens, 0);
    for (final duringOpen in [false, true]) {
      final cancellation = SourceInspectionCancellation();
      final access = MemorySourceAccess([97, 98, 99]);
      if (duringOpen) {
        access.onOpen = () async => cancellation.cancel();
      } else {
        access.onRead = () async => cancellation.cancel();
      }
      await expectLater(
        SourceFileInspector(access: access)
            .inspect(source, cancellation: cancellation),
        throwsA(issue(SourceFileIssue.cancelled)),
      );
      expect(access.closes, 1);
    }
  });

  test('读取失败关闭句柄，关闭错误不掩盖原始错误', () async {
    final failure = const SourceFileInspectionException(
      SourceFileIssue.unavailable,
    );
    final access = MemorySourceAccess([97])
      ..onRead = () async {
        throw failure;
      }
      ..closeError = StateError('模拟关闭失败');
    await expectLater(
      SourceFileInspector(access: access).inspect(source),
      throwsA(same(failure)),
    );
    expect(access.closes, 1);
  });

  test('读取成功但关闭失败不返回成功结果', () async {
    final failure = StateError('模拟关闭失败');
    final access = MemorySourceAccess([97])..closeError = failure;
    await expectLater(
      SourceFileInspector(access: access).inspect(source),
      throwsA(same(failure)),
    );
    expect(access.closes, 1);
  });

  test('关闭句柄期间取消也不返回已取消的成功结果', () async {
    final cancellation = SourceInspectionCancellation();
    final access = MemorySourceAccess([97])
      ..onClose = () async {
        cancellation.cancel();
      };
    await expectLater(
      SourceFileInspector(access: access)
          .inspect(source, cancellation: cancellation),
      throwsA(issue(SourceFileIssue.cancelled)),
    );
    expect(access.closes, 1);
  });

  test('分块大小和内容摘要格式校验有效，版本比较同时核对长度与摘要', () {
    for (final size in [0, -1, 1024 * 1024 + 1]) {
      expect(
        () => SourceFileInspector(
          access: MemorySourceAccess([]),
          blockSize: size,
        ),
        throwsArgumentError,
      );
    }
    expect(
      () => FileContentVersion(sizeBytes: -1, sha256Hex: abcHash),
      throwsFormatException,
    );
    expect(
      () => FileContentVersion(sizeBytes: 3, sha256Hex: abcHash.toUpperCase()),
      throwsFormatException,
    );
    final version = FileContentVersion(sizeBytes: 3, sha256Hex: abcHash);
    expect(version, FileContentVersion(sizeBytes: 3, sha256Hex: abcHash));
    expect(
      version,
      isNot(FileContentVersion(sizeBytes: 4, sha256Hex: abcHash)),
    );
  });
}
