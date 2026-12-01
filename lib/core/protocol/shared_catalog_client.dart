import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/peer_address.dart';
import '../models/terminal_identity.dart';
import 'shared_catalog.dart';
import 'terminal_metadata.dart';
import '../transfer/download_models.dart';

/// 清单读取失败保留协议原因；消息用于中文界面，网络异常仍保留原类型。
class SharedCatalogException implements Exception {
  const SharedCatalogException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 按已核验的候选地址读取共享清单，再次核对响应 ID，防止地址复用串用文件。
/// 禁止代理与重定向，整个请求共用超时和字节上限，结束后强制释放连接。
class SharedCatalogClient {
  SharedCatalogClient({
    this.timeout = const Duration(seconds: 5),
    this.maxResponseBytes = 2 * 1024 * 1024,
  }) {
    if (timeout <= Duration.zero || maxResponseBytes < 1) {
      throw ArgumentError('清单请求超时和响应上限必须为正数');
    }
  }
  final Duration timeout;
  final int maxResponseBytes;

  Future<SharedCatalog> fetch(
    PeerAddress address, {
    required String expectedTerminalId,
    TransferCancellation? cancellation,
  }) async {
    if (!TerminalIdentity.isValidId(expectedTerminalId)) {
      throw ArgumentError('期望终端 ID 无效');
    }
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    final unregister = cancellation?.listen(() => client.close(force: true));
    client.connectionTimeout = timeout;
    try {
      cancellation?.check();
      final catalog =
          await _read(
            client,
            Uri(
              scheme: 'http',
              host: address.host,
              port: address.port,
              path: '/v1/shares',
            ),
          ).timeout(
            timeout,
            onTimeout: () => throw TimeoutException('读取共享清单超时', timeout),
          );
      if (catalog.terminalId != expectedTerminalId) {
        throw const SharedCatalogException('共享清单的终端 ID 与期望值不一致');
      }
      cancellation?.check();
      if (catalog.protocolVersion != TerminalMetadata.currentProtocolVersion) {
        throw const SharedCatalogException('不支持对方的共享清单协议版本');
      }
      return catalog;
    } finally {
      unregister?.call();
      client.close(force: true);
    }
  }

  Future<SharedCatalog> _read(HttpClient client, Uri uri) async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw SharedCatalogException('读取共享清单失败：HTTP 状态码为 ${response.statusCode}');
    }
    final type = response.headers.contentType;
    final charset = type?.charset?.toLowerCase();
    if (type?.mimeType != 'application/json' ||
        (charset != null && charset != 'utf-8')) {
      throw const SharedCatalogException('共享清单响应类型或编码无效');
    }
    if (response.contentLength > maxResponseBytes) {
      throw const SharedCatalogException('共享清单超过大小上限');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > maxResponseBytes) {
        throw const SharedCatalogException('共享清单超过大小上限');
      }
      bytes.addAll(chunk);
    }
    try {
      return SharedCatalog.fromJson(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      throw const SharedCatalogException('共享清单响应格式无效');
    }
  }
}
