import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/protocol/terminal_metadata.dart';

const sampleId = '919108f7-52d1-4320-9bac-f847db4148a8';

Map<String, Object?> validJson() => {
  'terminalId': sampleId,
  'name': '书房电脑',
  'platform': 'windows',
  'protocolVersion': 1,
};

void main() {
  test('读取元数据接口生成的 JSON，不改变字段内容', () {
    final original = TerminalMetadata(
      terminalId: sampleId,
      name: '书房电脑',
      platform: PeerPlatform.windows,
    );
    final decoded = jsonDecode(jsonEncode(original.toJson()));
    final restored = TerminalMetadata.fromJson(decoded);
    expect(restored.toJson(), original.toJson());
  });

  test('拒绝非对象 JSON 根节点及未经解码的 JSON 字符串', () {
    for (final value in [
      null,
      1,
      true,
      [],
      '{}',
      <int, String>{1: 'value'},
    ]) {
      expect(() => TerminalMetadata.fromJson(value), throwsFormatException);
    }
  });

  test('四个字段均必填，不推测缺失的版本号', () {
    for (final field in validJson().keys) {
      final json = validJson()..remove(field);
      expect(
        () => TerminalMetadata.fromJson(json),
        throwsFormatException,
        reason: field,
      );
    }
  });

  test('拒绝错误字段类型，不进行隐式类型转换', () {
    for (final field in ['terminalId', 'name', 'platform']) {
      for (final value in [null, 123, true, [], {}]) {
        final json = validJson()..[field] = value;
        expect(
          () => TerminalMetadata.fromJson(json),
          throwsFormatException,
          reason: field,
        );
      }
    }
    for (final value in [null, '1', 1.0, true, []]) {
      final json = validJson()..['protocolVersion'] = value;
      expect(() => TerminalMetadata.fromJson(json), throwsFormatException);
    }
  });

  test('ID、名称、平台代码无效或版本号非正整数时报告格式错误', () {
    final cases = <Map<String, Object?>>[
      {'terminalId': 'bad'},
      {'terminalId': sampleId.toUpperCase()},
      {'name': ''},
      {'name': ' '},
      {'name': '一\n二'},
      {'name': 'a' * 41},
      {'platform': ''},
      {'platform': ' '},
      {'protocolVersion': 0},
      {'protocolVersion': -1},
    ];
    for (final replacement in cases) {
      final json = validJson()..addAll(replacement);
      expect(() => TerminalMetadata.fromJson(json), throwsFormatException);
    }
  });

  test('未知平台字符串保持为未知，不映射为已知平台', () {
    final json = validJson()..['platform'] = 'future-os';
    final metadata = TerminalMetadata.fromJson(json);
    expect(metadata.platform, PeerPlatform.unknown);
    expect(metadata.terminalId, sampleId);
    expect(
      TerminalMetadata.fromJson(validJson()..['platform'] = 'ipados').platform,
      PeerPlatform.ipados,
    );
  });

  test('保留格式合法的未来协议版本，交由后续兼容性检查处理', () {
    final metadata = TerminalMetadata.fromJson(
      validJson()..['protocolVersion'] = 2,
    );
    expect(metadata.protocolVersion, 2);
  });

  test('忽略额外字段，不将其加入公开模型', () {
    final json = validJson()
      ..['path'] = r'C:\private\file.txt'
      ..['futureField'] = {'enabled': true};
    expect(TerminalMetadata.fromJson(json).toJson(), validJson());
  });

  test('名称去除首尾空白的规则与本机构造元数据一致', () {
    final metadata = TerminalMetadata.fromJson(
      validJson()..['name'] = '  书房电脑  ',
    );
    expect(metadata.name, '书房电脑');
  });
}
