import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';

import '../sharing/source_file_inspector_test.dart' show abcHash;
import '../subscriptions/subscriptions_repository_test.dart'
    show shareId, version;

void main() {
  test('旧清单默认可用，新字段可往返且只包含公开内容信息', () {
    final legacy = {
      'shareId': shareId,
      'name': '文件.txt',
      'sizeBytes': 3,
      'version': version,
    };
    final old = SharedFileMetadata.fromJson(legacy);
    expect(old.available, true);
    expect(old.contentSha256, isNull);
    expect(old.toJson(), legacy);
    final checked = SharedFileMetadata.fromJson({
      ...legacy,
      'contentSha256': abcHash,
    });
    expect(
      SharedFileMetadata.fromJson(checked.toJson()).contentSha256,
      abcHash,
    );
    final unavailable = SharedFileMetadata.fromJson({
      ...legacy,
      'available': false,
    });
    expect(SharedFileMetadata.fromJson(unavailable.toJson()).available, false);
  });

  test('可用性字段类型及摘要格式无效时拒绝解析', () {
    final legacy = {
      'shareId': shareId,
      'name': '文件.txt',
      'sizeBytes': 3,
      'version': version,
    };
    for (final change in [
      {'available': 'false'},
      {'available': null},
      {'contentSha256': 3},
      {'contentSha256': '错误摘要'},
      {'contentSha256': abcHash.toUpperCase()},
    ]) {
      expect(
        () => SharedFileMetadata.fromJson({...legacy, ...change}),
        throwsFormatException,
      );
    }
  });
}
