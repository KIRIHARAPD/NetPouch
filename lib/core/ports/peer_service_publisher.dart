/// 发布可被其他终端发现的服务，与服务浏览分开管理。
abstract interface class PeerServicePublisher {
  /// 是否仍持有尚未成功撤销的注册；不代表网络一定可达。
  bool get isPublished;

  /// 调用方须先启动可接受局域网连接的 HTTP 服务，再传入实际端口。
  /// 相同 ID、端口的重复发布不产生额外注册。
  /// 修改发布资料前须先成功撤销旧注册，不能同时发布两个服务。
  Future<void> publish({required String terminalId, required int port});

  /// 撤销当前发布；尚未发布时也可安全调用。
  /// 失败时保留注册状态，不能假定对方已收到下线通知。
  Future<void> unpublish();

  /// 撤销发布并永久关闭；关闭后禁止再次发布。
  /// 关闭失败时允许调用方再次请求清理，原生操作能否恢复由平台决定。
  Future<void> close();
}
