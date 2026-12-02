import '../models/transfer_record.dart';

/// 历史与传输检查点分开保存，写入失败不能撤销实际的收发或文件提交结果。
abstract interface class TransferHistoryStore {
  Future<List<TransferRecord>> load();
  Future<void> save(List<TransferRecord> records);
}
