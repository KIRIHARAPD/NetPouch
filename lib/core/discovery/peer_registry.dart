import 'dart:async';

import '../models/peer.dart';
import '../models/peer_discovery_event.dart';
import 'peer_resolver.dart';

/// 当前观察及核验结果，不承担历史终端和离线判定。
class PeerRegistrySnapshot {
  PeerRegistrySnapshot._({
    Map<String, PeerResolution> resolutions = const {},
    Iterable<String> pendingServiceKeys = const [],
    Map<String, Object> errors = const {},
    Iterable<Peer> peers = const [],
  }) : resolutions = Map.unmodifiable(resolutions),
       pendingServiceKeys = Set.unmodifiable(pendingServiceKeys),
       errors = Map.unmodifiable(errors),
       peers = List.unmodifiable(peers);

  final Map<String, PeerResolution> resolutions;
  final Set<String> pendingServiceKeys;
  // 单条解析失败或核验器意外异常；逐地址失败仍保存在 resolutions 中。
  final Map<String, Object> errors;
  final List<Peer> peers;
}

/// 管理运行时转交的发现事件，按服务键隔离迟到结果，再按终端 ID 合并。
class PeerRegistry {
  PeerRegistry({required this._resolve});

  final Future<PeerResolution> Function(PeerDiscovered) _resolve;
  final _changes = StreamController<PeerRegistrySnapshot>.broadcast();
  final _tokens = <String, Object>{};
  final _observations = <String, PeerDiscovered>{};
  final _pending = <String, Future<void>>{};
  final _resolutions = <String, PeerResolution>{};
  final _errors = <String, Object>{};
  PeerRegistrySnapshot _snapshot = PeerRegistrySnapshot._();
  bool _closed = false;

  PeerRegistrySnapshot get snapshot => _snapshot;

  /// 广播后续快照；调用方订阅后读取 snapshot 作为初始状态。
  Stream<PeerRegistrySnapshot> get changes => _changes.stream;

  /// 立即登记观察变化，返回的 Future 只等待本次事件的核验完成。
  Future<void> handle(PeerDiscoveryEvent event) {
    if (_closed) return Future.error(StateError('发现记录管理器已关闭'));
    final key = event.serviceKey;
    switch (event) {
      case PeerServiceResolutionFailed():
        _tokens[key] = Object();
        _observations.remove(key);
        _pending.remove(key);
        _resolutions.remove(key);
        _errors[key] = event.error;
        _emit();
        return Future.value();
      case PeerServiceRemoved():
        if (_tokens.remove(key) == null) return Future.value();
        _observations.remove(key);
        _pending.remove(key);
        _resolutions.remove(key);
        _errors.remove(key);
        _emit();
        return Future.value();
      case PeerDiscovered():
        final pending = _pending[key];
        if (identical(_observations[key], event) && pending != null) {
          return pending;
        }
        // 使用独立对象，避免移除后重新出现的记录复用旧的世代编号。
        final token = Object();
        _tokens[key] = token;
        _observations[key] = event;
        _resolutions.remove(key);
        _errors.remove(key);
        final operation = _verify(event, token);
        _pending[key] = operation;
        // 新快照尚未核验时，旧地址立即退出有效地址集合。
        _emit();
        return operation;
    }
  }

  bool _isCurrent(String key, Object token) =>
      !_closed && identical(_tokens[key], token);

  Future<void> _verify(PeerDiscovered event, Object token) async {
    final key = event.serviceKey;
    try {
      // 即使注入函数同步抛错，也要等 handle 登记 pending 后再处理结果。
      final result = await Future.sync(() => _resolve(event));
      if (!_isCurrent(key, token)) return;
      if (!identical(result.observation, event)) {
        throw StateError('核验结果与当前发现观察不匹配');
      }
      _resolutions[key] = result;
    } catch (error) {
      if (_isCurrent(key, token)) _errors[key] = error;
    } finally {
      if (_isCurrent(key, token)) {
        _pending.remove(key);
        _emit();
      }
    }
  }

  void _emit() {
    _snapshot = PeerRegistrySnapshot._(
      resolutions: _resolutions,
      pendingServiceKeys: _pending.keys,
      errors: _errors,
      peers: _mergePeers(),
    );
    _changes.add(_snapshot);
  }

  List<Peer> _mergePeers() {
    final groups = <String, List<Peer>>{};
    // 固定顺序，使同一观察时间的资料不受请求完成顺序影响。
    for (final key in _resolutions.keys.toList()..sort()) {
      final result = _resolutions[key]!;
      final peer = result.peer;
      if (result.status == PeerResolutionStatus.verified && peer != null) {
        (groups[peer.terminalId] ??= []).add(peer);
      }
    }
    final peers = <Peer>[];
    for (final id in groups.keys.toList()..sort()) {
      final records = groups[id]!;
      var latest = records.first;
      for (final peer in records.skip(1)) {
        if (peer.lastSeenAt.isAfter(latest.lastSeenAt)) latest = peer;
      }
      peers.add(
        latest.copyWith(
          addresses: [for (final peer in records) ...peer.addresses],
        ),
      );
    }
    return peers;
  }

  /// 开始新一轮浏览前使旧观察失效，保留变化流；关闭后调用不产生新事件。
  void clear() {
    if (_closed) return;
    _clearObservations();
  }

  void _clearObservations() {
    _tokens.clear();
    _observations.clear();
    _pending.clear();
    _resolutions.clear();
    _errors.clear();
    _emit();
  }

  /// 使所有观察失效；不等待底层请求或暂停的订阅，迟到结果会被忽略。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _clearObservations();
    unawaited(_changes.close());
  }
}
