import '../models/peer_discovery_event.dart';

/// 浏览及解析 NetPouch 服务的平台接口。
/// 服务发布和已核对的终端状态由其他组件负责。
abstract interface class PeerDiscovery {
  /// 广播事件流；在启动前订阅，以接收最初的发现记录。
  /// 同一 serviceKey 的后续发现事件会替换之前的快照。
  /// 单条解析失败使用 PeerServiceResolutionFailed，不中断其他记录。
  /// 整轮浏览故障通过流错误报告，启动失败由 start 返回异常。
  Stream<PeerDiscoveryEvent> get events;

  /// 开始新一轮浏览；运行中重复调用不产生额外操作。
  /// 具体实现须按调用顺序串行执行生命周期操作。
  Future<void> start();

  /// 停止浏览并释放原生浏览资源；尚未启动时也可安全调用。
  /// 完成后不再产生发现事件，直到再次调用 start。
  /// 保留事件流；调用方在停止或重新启动时清除旧的观察记录，
  /// 但不能将本机发现状态重置直接视为远端终端离线。
  Future<void> stop();

  /// 停止浏览并永久关闭事件流；重复关闭不产生额外操作，
  /// 关闭后再次启动须抛出 StateError。
  Future<void> close();
}
