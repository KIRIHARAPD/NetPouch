/// 浏览与发布共用的 DNS-SD 协议标识，修改时须同时考虑两端兼容性。
abstract final class ServiceDiscoveryProtocol {
  static const serviceType = '_netpouch._tcp';
  static const terminalIdKey = 'terminalId';
}
