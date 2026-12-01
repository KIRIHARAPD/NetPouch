import 'dart:convert';
import 'dart:io';

import 'package:netpouch/core/models/peer.dart';
import 'package:netpouch/core/models/peer_address.dart';
import 'package:netpouch/core/protocol/shared_catalog.dart';
import 'package:netpouch/core/transfer/file_download_service.dart';
import 'package:netpouch/platform/local_download_target.dart';
import 'package:netpouch/storage/download_checkpoints_json_store.dart';

/// 独立进程真实接收文件；测试会强制终止它，不能借助正常关闭流程补存进度。
Future<void> main(List<String> args) async {
  final service = FileDownloadService(
    targets: LocalDownloadTargetFactory(),
    checkpoints: DownloadCheckpointsJsonStore(File(args[3])),
    checkpointBytes: int.parse(args[5]),
    checkpointInterval: const Duration(minutes: 1),
  );
  await service.restore();
  final file = SharedFileMetadata.fromJson(jsonDecode(args[4]));
  final peer = Peer(
    terminalId: args[6],
    name: '测试提供方',
    platform: PeerPlatform.windows,
    protocolVersion: 1,
    addresses: [PeerAddress(host: args[0], port: int.parse(args[1]))],
    isOnline: true,
    lastSeenAt: DateTime.now().toUtc(),
  );
  await service.download(
    peer,
    file,
    destination: args[2],
    onProgress: (received, _) {
      stdout.writeln(jsonEncode({'received': received}));
    },
  );
  await service.close();
}
