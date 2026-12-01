import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/terminal_identity.dart';
import 'package:netpouch/core/ports/terminal_identity_store.dart';
import 'package:netpouch/core/terminal/terminal_identity_repository.dart';
import 'package:netpouch/features/settings/settings_view_model.dart';
import 'package:netpouch/storage/terminal_identity_file_store.dart';

const sampleId = '919108f7-52d1-4320-9bac-f847db4148a8';

class FailingIdentityStore implements TerminalIdentityStore {
  @override
  Future<TerminalIdentity> loadOrCreate() async =>
      const TerminalIdentity(terminalId: sampleId, name: '本机');
  @override
  Future<void> save(TerminalIdentity identity) async =>
      throw const FileSystemException('没有写入权限');
  @override
  Future<void> close() async {}
}

void main() {
  late Directory directory;
  setUp(
    () async =>
        directory = await Directory.systemTemp.createTemp('netpouch-identity-'),
  );
  tearDown(() async => directory.delete(recursive: true));

  test('首次启动生成有效的小写 UUIDv4，重启后保留原 ID', () async {
    final firstStore = await TerminalIdentityFileStore.open(
      directory,
      defaultName: '书房电脑',
    );
    final first = await firstStore.loadOrCreate();
    expect(TerminalIdentity.isValidId(first.terminalId), true);
    expect(first.name, '书房电脑');
    await firstStore.close();
    final reopened = await TerminalIdentityFileStore.open(
      directory,
      defaultName: '另一个系统名称',
    );
    addTearDown(reopened.close);
    final restored = await reopened.loadOrCreate();
    expect(restored.terminalId, first.terminalId);
    expect(restored.name, first.name);
  });

  test('改名后持久保存新名称，并保留原 ID', () async {
    final store = await TerminalIdentityFileStore.open(
      directory,
      defaultName: '本机',
    );
    final repository = TerminalIdentityRepository(
      identity: await store.loadOrCreate(),
      store: store,
    );
    final id = repository.identity.terminalId;
    final changes = <TerminalIdentity>[];
    final subscription = repository.changes.listen(changes.add);
    await repository.rename('  客厅电脑  ');
    await repository.close();
    await subscription.cancel();
    expect(changes.single.name, '客厅电脑');
    final reopened = await TerminalIdentityFileStore.open(directory);
    addTearDown(reopened.close);
    final restored = await reopened.loadOrCreate();
    expect(restored.name, '客厅电脑');
    expect(restored.terminalId, id);
  });

  test('不同应用数据目录使用各自独立的终端身份', () async {
    final one = await TerminalIdentityFileStore.open(
      Directory('${directory.path}/one'),
    );
    final two = await TerminalIdentityFileStore.open(
      Directory('${directory.path}/two'),
    );
    addTearDown(one.close);
    addTearDown(two.close);
    expect(
      (await one.loadOrCreate()).terminalId,
      isNot((await two.loadOrCreate()).terminalId),
    );
  });

  test('已初始化的身份文件缺失时，不自动生成新身份', () async {
    final store = await TerminalIdentityFileStore.open(directory);
    addTearDown(store.close);
    await store.loadOrCreate();
    await File('${directory.path}/terminal_identity.json').delete();
    await expectLater(store.loadOrCreate(), throwsFormatException);
    expect(
      await File('${directory.path}/terminal_identity.json').exists(),
      false,
    );
  });

  test('保留损坏的身份数据并报告错误', () async {
    final store = await TerminalIdentityFileStore.open(directory);
    addTearDown(store.close);
    final file = File('${directory.path}/terminal_identity.json');
    for (final contents in [
      'broken json',
      '{"version":2}',
      '{"version":1,"terminalId":"bad","name":"本机"}',
    ]) {
      await file.writeAsString(contents);
      await expectLater(store.loadOrCreate(), throwsFormatException);
      expect(await file.readAsString(), contents);
    }
  });

  test('第二个 Windows 实例不能获取同一应用数据目录的锁', () async {
    final first = await TerminalIdentityFileStore.open(directory);
    await expectLater(
      TerminalIdentityFileStore.open(directory),
      throwsA(isA<AppAlreadyRunningException>()),
    );
    await first.close();
    final next = await TerminalIdentityFileStore.open(directory);
    await next.close();
  }, skip: !Platform.isWindows);

  test('保存名称失败时，ID 和显示名称均保持不变', () async {
    final repository = TerminalIdentityRepository(
      identity: const TerminalIdentity(terminalId: sampleId, name: '本机'),
      store: FailingIdentityStore(),
    );
    addTearDown(repository.close);
    final vm = SettingsViewModel(terminalRepository: repository);
    addTearDown(vm.dispose);
    expect(await vm.saveName('新名称'), false);
    expect(repository.identity.terminalId, sampleId);
    expect(repository.identity.name, '本机');
    expect(vm.error, isNotNull);
    expect(vm.saving, false);
  });

  test('拒绝空白、多行及超长终端名称', () async {
    final repository = TerminalIdentityRepository(
      identity: const TerminalIdentity(terminalId: sampleId, name: '本机'),
    );
    addTearDown(repository.close);
    final vm = SettingsViewModel(terminalRepository: repository);
    addTearDown(vm.dispose);
    for (final name in [' ', '一\n二', 'a' * 41]) {
      expect(await vm.saveName(name), false);
      expect(repository.identity.name, '本机');
    }
  });
}
