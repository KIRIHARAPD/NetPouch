import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/sharing/shared_files_repository.dart';
import 'package:netpouch/storage/shared_files_json_store.dart';

import '../core/sharing/shared_sources_service_test.dart'
    show service, entry, InspectionStub;
import '../core/sharing/source_file_inspector_test.dart' show abcHash;

void main() {
  late Directory directory;
  late File file;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'netpouch-content-store-',
    );
    file = File('${directory.path}/shared_files.json');
  });
  tearDown(() => directory.delete(recursive: true));

  test('摘要和登记版本保存为 v3，恢复后先重新检查而不是直接标为可用', () async {
    final repository = SharedFilesRepository(store: SharedFilesJsonStore(file));
    await repository.addAll([entry]);
    final sources = service(repository, InspectionStub());
    await sources.refresh();
    final version = repository.files.single.version;
    final id = repository.files.single.shareId;
    await sources.close();
    await repository.close();
    final restarted = SharedFilesRepository(store: SharedFilesJsonStore(file));
    await restarted.restore();
    expect(restarted.files.single.contentSha256, abcHash);
    expect(restarted.files.single.version, version);
    expect(restarted.files.single.shareId, id);
    final checks = service(restarted, InspectionStub());
    expect(checks.catalogFiles.single.available, false);
    await checks.refresh();
    expect(checks.catalogFiles.single.available, true);
    await checks.close();
    await restarted.close();
    expect(jsonDecode(await file.readAsString())['version'], 3);
  });

  test('v2 旧记录保持共享 ID 和版本，建立摘要基线后再升级为 v3', () async {
    await SharedFilesJsonStore(file).save([entry]);
    final old = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    old['version'] = 2;
    for (final value in old['files'] as List) {
      (value as Map).remove('contentSha256');
    }
    await file.writeAsString(jsonEncode(old));
    final repository = SharedFilesRepository(store: SharedFilesJsonStore(file));
    await repository.restore();
    final before = repository.files.single;
    final checks = service(repository, InspectionStub());
    await checks.refresh();
    expect(repository.files.single.shareId, before.shareId);
    expect(repository.files.single.version, before.version);
    expect(repository.files.single.contentSha256, abcHash);
    await checks.close();
    await repository.close();
    expect(jsonDecode(await file.readAsString())['version'], 3);
  });

  test('v3 摘要损坏时拒绝恢复且不覆盖文件', () async {
    await SharedFilesJsonStore(file).save([entry]);
    final value = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    ((value['files'] as List).single as Map)['contentSha256'] = '损坏摘要';
    final contents = jsonEncode(value);
    await file.writeAsString(contents);
    await expectLater(SharedFilesJsonStore(file).load(), throwsFormatException);
    expect(await file.readAsString(), contents);
  });
}
