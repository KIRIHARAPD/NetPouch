import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/peer_address.dart';
import 'terminal_metadata.dart';
import 'shared_catalog.dart';

/// 默认监听 IPv4 回环地址，也可由调用方指定具体的本机网卡地址。
class LocalHttpServer {
  LocalHttpServer({
    required this._metadataProvider,
    this._catalogProvider,
    this._contentHandler,
    int port = 0,
    InternetAddress? bindAddress,
  }) : _requestedPort = port,
       _bindAddress = bindAddress ?? InternetAddress.loopbackIPv4 {
    RangeError.checkValueInInterval(
      port,
      0,
      65535,
      'port',
      '监听端口须在 0–65535 之间',
    );
    final bytes = _bindAddress.rawAddress;
    if ((_bindAddress.type != InternetAddressType.IPv4 &&
            _bindAddress.type != InternetAddressType.IPv6) ||
        bytes.every((byte) => byte == 0) ||
        _bindAddress.isMulticast ||
        (_bindAddress.type == InternetAddressType.IPv4 &&
            bytes.every((byte) => byte == 255))) {
      throw ArgumentError.value(
        _bindAddress.address,
        'bindAddress',
        '请指定具体的本机单播地址，不能使用未指定地址、组播或广播地址',
      );
    }
  }

  final InternetAddress _bindAddress;
  // 设为 0 时，由操作系统分配可用端口。
  final int _requestedPort;
  // 每次请求读取最新资料，保存名称后无需重启服务。
  final TerminalMetadata Function() _metadataProvider;
  final SharedCatalog Function()? _catalogProvider;
  final Future<void> Function(HttpRequest)? _contentHandler;
  static const maxCatalogBytes = 2 * 1024 * 1024;
  HttpServer? _server;
  StreamSubscription<HttpRequest>? _requests;
  Future<void> _pending = Future.value();

  bool get isRunning => _server != null;

  /// 实际绑定的具体地址及端口；是否能跨机访问还取决于路由和防火墙。
  PeerAddress? get address {
    final server = _server;
    return server == null
        ? null
        : PeerAddress(host: server.address.address, port: server.port);
  }

  Future<PeerAddress> start() => _enqueue(() async {
    if (_server != null) return address!;

    final server = await HttpServer.bind(
      _bindAddress,
      _requestedPort,
      v6Only: _bindAddress.type == InternetAddressType.IPv6,
    );
    _server = server;
    _requests = server.listen(
      _handleRequest,
      onError: (Object error) {
        // 停止不可用的监听器，后续仍可重新尝试启动。
        unawaited(stop());
      },
    );
    return address!;
  });

  Future<void> stop() => _enqueue(() async {
    final server = _server;
    if (server == null) return;

    await server.close(force: true);
    await _requests?.cancel();
    _requests = null;
    _server = null;
  });

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (_contentHandler != null &&
          request.uri.path.startsWith('/v1/shares/')) {
        await _contentHandler(request);
        return;
      }
      final response = request.response;
      final catalog =
          request.uri.path == '/v1/shares' && _catalogProvider != null;
      if (request.uri.path != '/v1/terminal' && !catalog) {
        response.statusCode = HttpStatus.notFound;
        response.contentLength = 0;
      } else if (request.method != 'GET') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set(HttpHeaders.allowHeader, 'GET');
        response.contentLength = 0;
      } else {
        final List<int> body;
        try {
          // 用专用 DTO 序列化，绝不能把本机 SharedFile 的路径直接返回。
          body = utf8.encode(
            jsonEncode(
              catalog
                  ? _catalogProvider().toJson()
                  : _metadataProvider().toJson(),
            ),
          );
          if (catalog && body.length > maxCatalogBytes) {
            response.statusCode = HttpStatus.serviceUnavailable;
            response.contentLength = 0;
            await response.close();
            return;
          }
        } catch (_) {
          response.statusCode = HttpStatus.internalServerError;
          response.contentLength = 0;
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.json;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.contentLength = body.length;
        response.add(body);
      }
      await response.close();
    } on IOException {
      // 响应过程中，客户端可能断开连接，监听器也可能停止。
    }
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final operation = _pending.then((_) => action());
    // 按顺序执行启动和停止，绑定失败后仍可继续使用队列。
    _pending = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    );
    return operation;
  }
}
