/// 安装实例的持久身份；改名和 DHCP 换址都不改变 terminalId。
class TerminalIdentity {
  const TerminalIdentity({required this.terminalId, required this.name});

  final String terminalId;
  final String name;

  /// 协议统一使用小写 UUIDv4，不从主机名、IP 或网卡硬件信息推导。
  static bool isValidId(String value) => RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  ).hasMatch(value);

  static bool isValidName(String value) =>
      value.trim().isNotEmpty &&
      value.runes.length <= 40 &&
      !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);
}
