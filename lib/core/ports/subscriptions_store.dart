import '../models/file_subscription.dart';

/// 订阅持久化边界，与本机共享清单分开保存，不依赖网络是否可用。
abstract interface class SubscriptionsStore {
  Future<List<FileSubscription>> load();
  Future<void> save(List<FileSubscription> subscriptions);
}
