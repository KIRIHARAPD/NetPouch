import 'package:uuid/uuid.dart';

import 'terminal_identity.dart';
import 'source_file_snapshot.dart';

/// 本机共享清单中的原文件引用，添加共享不会复制文件内容。
/// path 和 referenceKey 只供本机使用，不能直接序列化为网络清单。
class SharedFile {
  const SharedFile({
    required this.name,
    required this.path,
    required this.referenceKey,
    required this.sizeBytes,
    this.shareId,
    this.version,
    this.contentSha256,
  });

  final String name;
  final String path;

  // 仅用于本机文件去重，不作为网络共享 ID。
  final String referenceKey;
  final int sizeBytes;

  /// 网络身份独立于本机路径，停止共享后再次加入会得到新的共享 ID。
  /// 只有尚未进入仓库的新引用和旧版持久化记录允许暂时缺少身份。
  final String? shareId;

  /// 不透明登记标记：摘要基线建立后，检查到内容变化时换号，不用它代替摘要。
  final String? version;

  /// 最近一次检查并保存的实际内容摘要，不代表文件之后不会再变化。
  final String? contentSha256;

  SharedFile withContent(FileContentVersion content) => SharedFile(
    name: name,
    path: path,
    referenceKey: referenceKey,
    shareId: shareId,
    sizeBytes: content.sizeBytes,
    contentSha256: content.sha256Hex,
    // 首次建立摘要基线且大小不变时保留登记版本，避免升级造成无意义更新。
    version:
        sizeBytes != content.sizeBytes ||
            (contentSha256 != null && contentSha256 != content.sha256Hex)
        ? const Uuid().v4()
        : version,
  );

  /// 分配一次并随清单保存，恢复和重复添加时保留已有身份。
  SharedFile identified() {
    if (contentSha256 != null &&
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(contentSha256!)) {
      throw const FormatException('共享文件内容摘要无效');
    }
    if (shareId != null || version != null) {
      if (shareId == null ||
          version == null ||
          !TerminalIdentity.isValidId(shareId!) ||
          !TerminalIdentity.isValidId(version!)) {
        throw const FormatException('共享 ID 或版本标记无效');
      }
      return this;
    }
    return SharedFile(
      name: name,
      path: path,
      referenceKey: referenceKey,
      sizeBytes: sizeBytes,
      shareId: const Uuid().v4(),
      version: const Uuid().v4(),
      contentSha256: contentSha256,
    );
  }
}
