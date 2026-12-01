import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 检查点专用链式摘要，与最终整文件 SHA-256 分开使用。
/// 固定 64 KiB 分块，内存与文件大小无关；快照最多再哈希一个未满块，不重读历史前缀。
class CheckpointDigest {
  static const algorithm = 'sha256-chain-v1';
  static const blockSize = 64 * 1024;
  final _buffer = Uint8List(blockSize);
  int _used = 0;
  List<int> _chain = sha256
      .convert(utf8.encode('NetPouch checkpoint v1'))
      .bytes;

  List<int> _next() {
    // 长度编码消除末尾短块和整块之间的歧义，链头负责区分用途。
    final bytes = Uint8List(32 + 4 + _used);
    bytes.setRange(0, 32, _chain);
    ByteData.sublistView(bytes).setUint32(32, _used);
    bytes.setRange(36, bytes.length, _buffer);
    return sha256.convert(bytes).bytes;
  }

  void add(List<int> bytes) {
    var offset = 0;
    while (offset < bytes.length) {
      final count = math.min(blockSize - _used, bytes.length - offset);
      _buffer.setRange(_used, _used + count, bytes, offset);
      _used += count;
      offset += count;
      if (_used == blockSize) {
        _chain = _next();
        _used = 0;
      }
    }
  }

  /// 不关闭也不改变计算状态，随后追加字节仍保持固定分块边界。
  String get snapshot => Digest(_used == 0 ? _chain : _next()).toString();

  static Future<String> of(Stream<List<int>> bytes) async {
    final digest = CheckpointDigest();
    await for (final chunk in bytes) {
      digest.add(chunk);
    }
    return digest.snapshot;
  }
}
