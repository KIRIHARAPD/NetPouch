import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/peer_address.dart';
import '../models/terminal_identity.dart';
import 'terminal_metadata.dart';

/// 协议层错误分类；网络断开和超时继续保留原本的异常类型。
enum TerminalMetadataError {
  httpStatus,
  invalidResponse,
  responseTooLarge,
  identityMismatch,
  unsupportedVersion,
}

/// 提供可判断的错误原因，避免调用方解析中文消息来分支处理。
class TerminalMetadataException implements Exception {
  const TerminalMetadataException(this.reason, {this.statusCode});

  final TerminalMetadataError reason;
  final int? statusCode;

  String get message => switch (reason) {
    TerminalMetadataError.httpStatus =>
      statusCode == null
          ? '终端资料请求失败：HTTP 状态异常'
          : '终端资料请求失败：HTTP 状态码为 $statusCode',
    TerminalMetadataError.invalidResponse => '终端资料响应格式或编码无效',
    TerminalMetadataError.responseTooLarge => '终端资料响应超过大小上限',
    TerminalMetadataError.identityMismatch => '对方终端 ID 与期望值不一致',
    TerminalMetadataError.unsupportedVersion => '不支持对方的协议版本',
  };

  @override
  String toString() => message;
}

/// 有界读取终端元数据，拒绝重定向并核对完整 ID 和协议版本。
/// 每次请求拥有独立连接，超时及失败也会释放连接资源。
class TerminalMetadataClient {
  TerminalMetadataClient({
    this.timeout = const Duration(seconds: 5),
    this.maxResponseBytes = 16 * 1024,
  }) {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', '请求超时时长必须大于零');
    }
    if (maxResponseBytes < 1) {
      throw ArgumentError.value(
        maxResponseBytes,
        'maxResponseBytes',
        '响应字节数上限必须为正整数',
      );
    }
  }

  final Duration timeout;
  final int maxResponseBytes;

  Future<TerminalMetadata> fetch(
    PeerAddress address, {
    required String expectedTerminalId,
  }) async {
    if (!TerminalIdentity.isValidId(expectedTerminalId)) {
      throw ArgumentError.value(
        expectedTerminalId,
        'expectedTerminalId',
        '期望终端 ID 必须是小写的完整 UUIDv4',
      );
    }
    final uri = Uri(
      scheme: 'http',
      host: address.host,
      port: address.port,
      path: '/v1/terminal',
    );
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = timeout;
    try {
      // 连接、接收响应头和读取响应正文共用同一个超时时限。
      final metadata = await _read(client, uri).timeout(
        timeout,
        onTimeout: () => throw TimeoutException('请求终端资料超时', timeout),
      );
      if (metadata.terminalId != expectedTerminalId) {
        throw const TerminalMetadataException(
          TerminalMetadataError.identityMismatch,
        );
      }
      if (metadata.protocolVersion != TerminalMetadata.currentProtocolVersion) {
        throw const TerminalMetadataException(
          TerminalMetadataError.unsupportedVersion,
        );
      }
      return metadata;
    } finally {
      // 超时后也关闭底层连接，避免请求继续占用资源。
      client.close(force: true);
    }
  }

  Future<TerminalMetadata> _read(HttpClient client, Uri uri) async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw TerminalMetadataException(
        TerminalMetadataError.httpStatus,
        statusCode: response.statusCode,
      );
    }
    final contentType = response.headers.contentType;
    final charset = contentType?.charset?.toLowerCase();
    if (contentType?.mimeType != 'application/json' ||
        (charset != null && charset != 'utf-8')) {
      throw const TerminalMetadataException(
        TerminalMetadataError.invalidResponse,
      );
    }
    if (response.contentLength > maxResponseBytes) {
      throw const TerminalMetadataException(
        TerminalMetadataError.responseTooLarge,
      );
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > maxResponseBytes) {
        throw const TerminalMetadataException(
          TerminalMetadataError.responseTooLarge,
        );
      }
      bytes.addAll(chunk);
    }
    try {
      return TerminalMetadata.fromJson(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      throw const TerminalMetadataException(
        TerminalMetadataError.invalidResponse,
      );
    }
  }
}
