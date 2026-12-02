import '../models/subscription_update.dart';

/// 记录用户选择的新版和目标位置，不保存网络地址或自动覆盖许可。
abstract interface class SubscriptionUpdatesStore {
  Future<List<SubscriptionUpdate>> load();
  Future<void> save(List<SubscriptionUpdate> updates);
}
