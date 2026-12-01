import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:nsd/nsd.dart' as nsd;

import '../core/models/peer_address.dart';
import '../core/models/peer_discovery_event.dart';
import '../core/ports/peer_discovery.dart';
import '../core/protocol/service_discovery_protocol.dart';

typedef StartServiceDiscovery = Future<nsd.Discovery> Function(
  String type, {
  bool autoResolve,
  nsd.IpLookupType ipLookupType,
});

/// Windows 原生 DNS-SD 浏览适配器；由应用运行时决定何时启动。
class WindowsPeerDiscovery implements PeerDiscovery {
  WindowsPeerDiscovery({
    StartServiceDiscovery? startDiscovery,
    Future<void> Function(nsd.Discovery)? stopDiscovery,
    Future<nsd.Service> Function(nsd.Service)? resolveService,
    Future<List<InternetAddress>> Function(String)? lookupAddresses,
  }) : _startDiscovery = startDiscovery ?? nsd.startDiscovery,
       _stopDiscovery = stopDiscovery ?? nsd.stopDiscovery,
       _resolveService = resolveService ?? nsd.resolve,
       _lookupAddresses = lookupAddresses ?? InternetAddress.lookup;

  static const serviceType = ServiceDiscoveryProtocol.serviceType;
  static const terminalIdKey = ServiceDiscoveryProtocol.terminalIdKey;

  final StartServiceDiscovery _startDiscovery;
  final Future<void> Function(nsd.Discovery) _stopDiscovery;
  final Future<nsd.Service> Function(nsd.Service) _resolveService;
  final Future<List<InternetAddress>> Function(String) _lookupAddresses;
  final _events = StreamController<PeerDiscoveryEvent>.broadcast();
  final _observations = <String, Object>{};
  final _reported = <String>{};
  nsd.Discovery? _discovery;
  Future<void> _pending = Future.value();
  Future<void>? _closing;
  bool _listening = false;
  bool _closeRequested = false;

  @override
  Stream<PeerDiscoveryEvent> get events => _events.stream;

  @override
  Future<void> start() {
    if (_closeRequested) return Future.error(StateError('设备发现服务已关闭'));
    return _enqueue(() async {
      if (_listening) return;
      if (_discovery != null) throw StateError('上次停止设备发现失败，请先重试停止');
      try {
        // 自行解析，才能捕获异步解析故障并通过事件流报告。
        final discovery = await _startDiscovery(
          serviceType,
          autoResolve: false,
          ipLookupType: nsd.IpLookupType.none,
        );
        _discovery = discovery;
        _listening = true;
        discovery.addServiceListener(_onService);
        // 原生浏览可能在启动返回前就已发现服务，须补读当前记录。
        for (final service in discovery.services) {
          _onService(service, nsd.ServiceStatus.found);
        }
      } catch (_) {
        throw StateError('无法启动 Windows 设备发现');
      }
    });
  }

  void _onService(nsd.Service service, nsd.ServiceStatus status) {
    if (!_listening || service.type != serviceType) return;
    final name = service.name;
    if (name == null || name.trim().isEmpty) return;
    // nsd 按名称及类型聚合服务，不提供网卡编号，不能伪造接口级记录键。
    final key = jsonEncode([serviceType, name]);
    if (status == nsd.ServiceStatus.lost) {
      _observations.remove(key);
      if (_reported.remove(key)) {
        _events.add(PeerServiceRemoved(serviceKey: key));
      }
      return;
    }
    final token = Object();
    _observations[key] = token;
    unawaited(_resolve(service, key, token));
  }

  Future<void> _resolve(nsd.Service service, String key, Object token) async {
    try {
      final resolved = await _resolveService(service);
      if (!_isCurrent(key, token)) return;
      final idBytes = resolved.txt?[terminalIdKey];
      final port = resolved.port;
      if (idBytes == null || port == null) {
        throw const FormatException('发现记录缺少终端 ID 或端口');
      }
      // Windows 的 nsd 解析只返回 SRV 主机名，须再查询它的 IP。
      // 限定 .local 名称，不把缺失地址的记录转为公网 DNS 查询。
      var addresses = resolved.addresses;
      if (addresses == null) {
        final host = resolved.host?.replaceFirst(RegExp(r'\.$'), '');
        if (host == null || !host.toLowerCase().endsWith('.local')) {
          throw const FormatException('发现记录缺少局域网主机名');
        }
        addresses = await _lookupAddresses(host);
        if (!_isCurrent(key, token)) return;
      }
      final event = PeerDiscovered(
        serviceKey: key,
        advertisedTerminalId: utf8.decode(idBytes),
        addresses: [
          for (final address in addresses)
            PeerAddress(host: address.address, port: port),
        ],
      );
      _reported.add(key);
      _events.add(event);
    } catch (error) {
      if (_isCurrent(key, token)) {
        _reported.add(key);
        _events.add(
          PeerServiceResolutionFailed(
            serviceKey: key,
            error: FormatException('无法解析 NetPouch 服务记录，或记录内容无效', error),
          ),
        );
      }
    }
  }

  bool _isCurrent(String key, Object token) =>
      _listening && identical(_observations[key], token);

  @override
  Future<void> stop() => _enqueue(_stop);

  Future<void> _stop() async {
    final discovery = _discovery;
    if (discovery == null) return;
    _listening = false;
    discovery.removeServiceListener(_onService);
    _observations.clear();
    _reported.clear();
    try {
      await _stopDiscovery(discovery);
    } catch (_) {
      // 保留句柄，允许重试释放；不能在停止失败时再启动第二次浏览。
      throw StateError('无法停止 Windows 设备发现，请重试');
    }
    _discovery = null;
    discovery.dispose();
  }

  @override
  Future<void> close() {
    _closeRequested = true;
    return _closing ??=
        _enqueue(() async {
          await _stop();
          // 已暂停的订阅不能阻塞原生资源释放；事件流会在订阅恢复后送达结束通知。
          unawaited(_events.close());
        }).catchError((Object error, StackTrace stack) {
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
