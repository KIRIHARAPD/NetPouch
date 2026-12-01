/// 当前连接地址，与终端的持久身份分开保存。
class PeerAddress {
  PeerAddress({required String host, required this.port}) : host = host.trim() {
    if (this.host.isEmpty || RegExp(r'[\s/\\?#@\[\]]').hasMatch(this.host)) {
      throw ArgumentError.value(host, 'host', '主机地址不能为空，且不能包含协议、路径或空白字符');
    }
    if (port < 1 || port > 65535) {
      throw ArgumentError.value(port, 'port', '端口号必须在 1–65535 之间');
    }
  }

  // 支持 IPv4、不带方括号的 IPv6，或服务发现解析出的主机名。
  final String host;
  final int port;

  @override
  bool operator ==(Object other) =>
      other is PeerAddress && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);
}
