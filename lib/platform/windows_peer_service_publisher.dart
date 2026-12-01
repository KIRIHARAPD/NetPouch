import 'dart:convert';
import 'dart:typed_data';

import 'package:nsd/nsd.dart' as nsd;

import '../core/models/terminal_identity.dart';
import '../core/ports/peer_service_publisher.dart';
import '../core/protocol/service_discovery_protocol.dart';

/// Windows 原生 DNS-SD 发布适配器，发布网卡范围由插件和系统决定。
class WindowsPeerServicePublisher implements PeerServicePublisher {
  WindowsPeerServicePublisher({
    Future<nsd.Registration> Function(nsd.Service)? registerService,
    Future<void> Function(nsd.Registration)? unregisterService,
  }) : _registerService = registerService ?? nsd.register,
       _unregisterService = unregisterService ?? nsd.unregister;

  final Future<nsd.Registration> Function(nsd.Service) _registerService;
  final Future<void> Function(nsd.Registration) _unregisterService;
  nsd.Registration? _registration;
  String? _terminalId;
  int? _port;
  bool _withdrawalFailed = false;
  bool _closeRequested = false;
  Future<void> _pending = Future.value();
  Future<void>? _closing;

  @override
  bool get isPublished => _registration != null;

  @override
  Future<void> publish({required String terminalId, required int port}) async {
    if (_closeRequested) throw StateError('服务发布器已关闭');
    if (!TerminalIdentity.isValidId(terminalId)) {
      throw ArgumentError.value(
        terminalId,
        'terminalId',
        '终端 ID 必须是小写的完整 UUIDv4',
      );
    }
    if (port < 1 || port > 65535) {
      throw ArgumentError.value(port, 'port', '发布端口必须在 1–65535 之间');
    }
    return _enqueue(() async {
      if (_withdrawalFailed) throw StateError('上次撤销服务失败，请先清理原注册');
      if (_registration != null) {
        if (_terminalId == terminalId && _port == port) return;
        throw StateError('请先撤销旧服务，再修改终端 ID 或端口');
      }
      final service = nsd.Service(
        // 使用稳定 ID，避免显示名称中的句点及改名影响服务记录的关联。
        // 平台发生名称冲突时可调整实例名，身份始终由 TXT 中的完整 ID 表达。
        name: 'netpouch-$terminalId',
        type: ServiceDiscoveryProtocol.serviceType,
        port: port,
        txt: {
          ServiceDiscoveryProtocol.terminalIdKey: Uint8List.fromList(
            utf8.encode(terminalId),
          ),
        },
      );
      try {
        // 必须保留平台实际返回的注册句柄，撤销时不能用请求资料自行重建。
        _registration = await _registerService(service);
        _terminalId = terminalId;
        _port = port;
      } catch (_) {
        throw StateError('无法发布 Windows 服务');
      }
    });
  }

  @override
  Future<void> unpublish() => _enqueue(_unpublish);

  Future<void> _unpublish() async {
    final registration = _registration;
    if (registration == null) return;
    try {
      await _unregisterService(registration);
    } catch (_) {
      _withdrawalFailed = true;
      throw StateError('无法撤销 Windows 服务，原注册状态尚未确认');
    }
    _registration = null;
    _terminalId = null;
    _port = null;
    _withdrawalFailed = false;
  }

  @override
  Future<void> close() {
    _closeRequested = true;
    return _closing ??= _enqueue(_unpublish)
        .catchError((Object error, StackTrace stack) {
          _closing = null;
          Error.throwWithStackTrace(error, stack);
        });
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final operation = _pending.then((_) => action());
    _pending = operation.catchError((Object error) {});
    return operation;
  }
}
