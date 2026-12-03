import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/features/settings/notification_settings.dart';
import 'package:netpouch/storage/notification_settings_json_store.dart';

import '../app/transfer_notifications_test.dart' show NoticeStore;

void main() {
  test('通知默认关闭，开关独立持久化并能重启恢复', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-notice-settings-',
    );
    final store = NotificationSettingsJsonStore(
      File('${directory.path}/settings.json'),
    );
    try {
      expect(await store.load(), false);
      final settings = NotificationSettings(store);
      await settings.restore();
      await settings.setEnabled(true);
      await settings.close();
      expect(await store.load(), true);
      await store.save(false);
      expect(await store.load(), false);
    } finally {
      await directory.delete(recursive: true);
    }
  });
  test('损坏、未知版本和超限设置保持关闭与只读，不覆盖原文件', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-notice-corrupt-',
    );
    final file = File('${directory.path}/settings.json');
    try {
      for (final raw in [
        '损坏',
        '{"version":2,"enabled":true}',
        '{"version":1.0,"enabled":true}',
        '大' * 1025,
      ]) {
        await file.writeAsString(raw);
        final settings = NotificationSettings(
          NotificationSettingsJsonStore(file),
        );
        await settings.restore();
        expect(settings.enabled, false);
        expect(settings.writable, false);
        await settings.setEnabled(true);
        await settings.close();
        expect(await file.readAsString(), raw);
      }
    } finally {
      await directory.delete(recursive: true);
    }
  });
  test('设置临时文件写入失败保留原开关，修复后可重试', () async {
    final directory = await Directory.systemTemp.createTemp(
      'netpouch-notice-write-',
    );
    final store = NotificationSettingsJsonStore(
      File('${directory.path}/settings.json'),
    );
    final settings = NotificationSettings(store);
    try {
      await store.save(false);
      await Directory('${store.file.path}.tmp').create();
      await settings.restore();
      await settings.setEnabled(true);
      expect(settings.enabled, false);
      expect(settings.error, contains('请重试'));
      expect(await store.load(), false);
      await Directory('${store.file.path}.tmp').delete();
      await settings.setEnabled(true);
      expect(settings.enabled, true);
      expect(await store.load(), true);
    } finally {
      await settings.close();
      await directory.delete(recursive: true);
    }
  });
  test('关闭等待已接纳的设置写入，重复关闭及重复点击不会产生并发保存', () async {
    final store = NoticeStore()..gate = Completer<void>();
    final settings = NotificationSettings(store);
    await settings.restore();
    final saving = settings.setEnabled(true);
    final closing = settings.close();
    expect(identical(closing, settings.close()), true);
    expect(settings.enabled, false);
    await settings.setEnabled(false);
    store.gate!.complete();
    await saving;
    await closing;
    expect(store.value, true);
  });
}
