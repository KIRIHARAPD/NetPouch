import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import '../models/terminal_identity.dart';
import '../ports/source_file_access.dart';
import '../sharing/shared_files_repository.dart';
import 'download_models.dart';
import 'byte_range.dart';

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// 完整或单区段发送，只按共享 ID 打开登记文件，最多同时服务两个请求。
/// 完整发送核对源文件摘要；区段由接收方合并后校验整文件，异常直接断开连接。
class FileContentSender {
  FileContentSender({
    required this.repository,
    required this.access,
    required this.terminalId,
    required this.isAvailable,
    this.sourceRevision,
    this.idleTimeout = const Duration(seconds: 15),
  });
  final SharedFilesRepository repository;
  final SourceFileAccess access;
  final String terminalId;
  final bool Function(String) isAvailable;
  final Object? Function(String)? sourceRevision;
  final Duration idleTimeout;
  final _active = <HttpResponse, Completer<void>>{};
  bool _closed = false;
  Future<void>? _closing;

  Future<void> _reject(HttpResponse response, int status) async {
    response.statusCode = status;
    response.contentLength = 0;
    await response.close();
  }

  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    final parts = request.uri.pathSegments;
    if (parts.length != 4 ||
        parts[0] != 'v1' ||
        parts[1] != 'shares' ||
        parts[3] != 'content' ||
        !TerminalIdentity.isValidId(parts[2]) ||
        request.uri.hasQuery) {
      return _reject(response, HttpStatus.notFound);
    }
    if (request.method != 'GET') {
      response.headers.set(HttpHeaders.allowHeader, 'GET');
      return _reject(response, HttpStatus.methodNotAllowed);
    }
    if (_closed || _active.length >= 2) {
      return _reject(response, HttpStatus.serviceUnavailable);
    }
    if (request.headers.value(FileTransferProtocol.terminalHeader) !=
        terminalId) {
      return _reject(response, HttpStatus.conflict);
    }
    final file = repository.fileFor(parts[2]);
    final token = repository.registrationToken(parts[2]);
    if (file == null || token == null) {
      return _reject(response, HttpStatus.notFound);
    }
    if (!isAvailable(parts[2]) || file.contentSha256 == null) {
      return _reject(response, HttpStatus.serviceUnavailable);
    }
    if (request.headers.value(FileTransferProtocol.versionHeader) !=
            file.version ||
        request.headers.value(HttpHeaders.ifMatchHeader) !=
            FileTransferProtocol.etag(file.contentSha256!)) {
      return _reject(response, HttpStatus.preconditionFailed);
    }
    final source = file;
    final readToken = sourceRevision?.call(parts[2]);
    if (sourceRevision != null && readToken == null) {
      return _reject(response, HttpStatus.serviceUnavailable);
    }
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    final range = rangeHeader == null
        ? null
        : ByteRange.parseRequest(rangeHeader, source.sizeBytes);
    if (rangeHeader != null && range == null) {
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */${source.sizeBytes}',
      );
      return _reject(response, HttpStatus.requestedRangeNotSatisfiable);
    }
    final done = Completer<void>();
    _active[response] = done;
    SourceFileReader? reader;
    var headersSent = false;
    bool current() =>
        !_closed &&
        isAvailable(source.shareId!) &&
        (sourceRevision == null ||
            identical(readToken, sourceRevision!(source.shareId!))) &&
        identical(token, repository.registrationToken(source.shareId!)) &&
        repository.fileFor(source.shareId!)?.version == source.version &&
        repository.fileFor(source.shareId!)?.contentSha256 ==
            source.contentSha256;
    try {
      final before = await access.probe(source.path);
      if (!current() || before.sizeBytes != source.sizeBytes) {
        return await _reject(response, HttpStatus.preconditionFailed);
      }
      reader = await access.open(source.path);
      if (!current() || !before.matches(await access.probe(source.path))) {
        return await _reject(response, HttpStatus.preconditionFailed);
      }
      response.headers.contentType = ContentType.binary;
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (range != null) {
        await reader.seek(range.start);
        if (!current()) {
          return await _reject(response, HttpStatus.preconditionFailed);
        }
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          range.contentRange,
        );
      }
      response.headers.set(
        HttpHeaders.etagHeader,
        FileTransferProtocol.etag(source.contentSha256!),
      );
      response.headers.set(FileTransferProtocol.terminalHeader, terminalId);
      response.headers.set(FileTransferProtocol.versionHeader, source.version!);
      response.headers.set(
        FileTransferProtocol.sizeHeader,
        source.sizeBytes.toString(),
      );
      response.bufferOutput = false;
      // 不设置 Content-Length，接收端必须等待分块响应正常结束后才能提交。
      headersSent = true;
      final digest = _DigestSink();
      final hash = sha256.startChunkedConversion(digest);
      var sent = 0;
      final responseLength = range?.length ?? source.sizeBytes;
      while (sent < responseLength) {
        if (!current()) throw const DownloadException('共享已停止或版本已改变');
        final bytes = await reader.read(
          math.min(64 * 1024, responseLength - sent),
        );
        if (bytes.isEmpty ||
            bytes.length > responseLength - sent ||
            !current()) {
          throw const DownloadException('源文件在发送期间发生变化');
        }
        hash.add(bytes);
        sent += bytes.length;
        response.add(bytes);
        await response.flush().timeout(idleTimeout);
      }
      if (((range == null || range.end == source.sizeBytes - 1) &&
              (await reader.read(1)).isNotEmpty) ||
          !current() ||
          !before.matches(await access.probe(source.path))) {
        throw const DownloadException('源文件在发送期间发生变化');
      }
      hash.close();
      // Range 只读取请求区段，接收方必须把本地前缀与新字节一起做完整摘要校验。
      if (range == null && digest.value.toString() != source.contentSha256) {
        throw const DownloadException('源文件内容与登记版本不一致');
      }
      await reader.close();
      reader = null;
      if (!current()) throw const DownloadException('共享已停止或版本已改变');
      await response.close().timeout(idleTimeout);
    } catch (_) {
      if (headersSent) {
        await _abort(response);
      } else {
        try {
          await _reject(response, HttpStatus.serviceUnavailable);
        } catch (_) {}
      }
    } finally {
      try {
        await reader?.close();
      } catch (_) {}
      _active.remove(response);
      done.complete();
    }
  }

  Future<void> _abort(HttpResponse response) async {
    try {
      // 已发送响应头后不能 detachSocket；deadline 会销毁连接而不写正常结束标记。
      unawaited(
        response.done.then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {},
        ),
      );
      response.deadline = Duration.zero;
    } catch (_) {}
  }

  Future<void> close() {
    _closed = true;
    return _closing ??= () async {
      final active = Map<HttpResponse, Completer<void>>.of(_active);
      await Future.wait(active.keys.map(_abort));
      await Future.wait(active.values.map((done) => done.future));
    }();
  }
}
