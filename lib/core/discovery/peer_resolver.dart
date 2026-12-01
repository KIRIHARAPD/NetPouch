import '../models/peer.dart';
import '../models/peer_address.dart';
import '../models/peer_discovery_event.dart';
import '../models/terminal_identity.dart';
import '../protocol/terminal_metadata.dart';
import '../protocol/terminal_metadata_client.dart';

enum PeerResolutionStatus { ignoredSelf, verified, unverified }

/// 一次发现观察的核验快照；未核验通过不等于终端已离线。
class PeerResolution {
  PeerResolution._({
    required this.observation,
    required this.status,
    this.peer,
    Map<PeerAddress, Object> failures = const {},
    Iterable<PeerAddress> unattemptedAddresses = const [],
  }) : failures = Map.unmodifiable(failures),
       unattemptedAddresses = List.unmodifiable(unattemptedAddresses);

  final PeerDiscovered observation;
  final PeerResolutionStatus status;
  // 只有实际通过身份和版本核验的地址才能进入此终端快照。
  final Peer? peer;
  final Map<PeerAddress, Object> failures;
  final List<PeerAddress> unattemptedAddresses;
}

/// 核验发现候选，不保存终端列表，也不决定旧终端何时离线。
class PeerResolver {
  PeerResolver({
    required this._localTerminalId,
    TerminalMetadataClient? client,
    DateTime Function()? clock,
    this.maxAddresses = 8,
  }) : _client = client ?? TerminalMetadataClient(),
       _clock = clock ?? DateTime.now {
    if (!TerminalIdentity.isValidId(_localTerminalId)) {
      throw ArgumentError.value(
        _localTerminalId,
        'localTerminalId',
        '本机终端 ID 必须是小写的完整 UUIDv4',
      );
    }
    if (maxAddresses < 1) {
      throw ArgumentError.value(maxAddresses, 'maxAddresses', '单次核验地址上限必须为正整数');
    }
  }

  final String _localTerminalId;
  final TerminalMetadataClient _client;
  final DateTime Function() _clock;
  final int maxAddresses;

  /// 先排除本机，再顺序尝试有限个候选，仅保留确实核验成功的地址。
  Future<PeerResolution> resolve(PeerDiscovered observation) async {
    if (observation.advertisedTerminalId == _localTerminalId) {
      return PeerResolution._(
        observation: observation,
        status: PeerResolutionStatus.ignoredSelf,
        unattemptedAddresses: observation.addresses,
      );
    }
    final verifiedAddresses = <PeerAddress>[];
    final failures = <PeerAddress, Object>{};
    TerminalMetadata? latest;
    DateTime? lastSeenAt;
    // 每次串行核验有限个地址，避免一条发现记录产生无限请求或连接。
    for (final address in observation.addresses.take(maxAddresses)) {
      final TerminalMetadata metadata;
      try {
        metadata = await _client.fetch(
          address,
          expectedTerminalId: observation.advertisedTerminalId,
        );
      } catch (error) {
        failures[address] = error;
        continue;
      }
      latest = metadata;
      lastSeenAt = _clock();
      verifiedAddresses.add(address);
    }
    final peer = latest == null
        ? null
        : Peer(
            terminalId: latest.terminalId,
            name: latest.name,
            platform: latest.platform,
            protocolVersion: latest.protocolVersion,
            addresses: verifiedAddresses,
            isOnline: true,
            lastSeenAt: lastSeenAt!,
          );
    return PeerResolution._(
      observation: observation,
      status: peer == null
          ? PeerResolutionStatus.unverified
          : PeerResolutionStatus.verified,
      peer: peer,
      failures: failures,
      unattemptedAddresses: observation.addresses.skip(maxAddresses),
    );
  }
}
