import '../models/source_file_snapshot.dart';

/// 只允许读取已登记的本机引用，隔离普通路径与未来的平台文件授权。
abstract interface class SourceFileAccess {
  /// 不存在、非普通文件或不可读取时返回明确异常，不静默跟随替换后的链接。
  Future<SourceFileStamp> probe(String path);
  Future<SourceFileReader> open(String path);
}

/// 一次检查只持有一个读取句柄；调用方必须在任何退出路径上关闭。
abstract interface class SourceFileReader {
  /// 顺序区段发送需要定位读取，不具备随机访问能力的适配器应明确报错。
  Future<void> seek(int offset);
  Future<List<int>> read(int maxBytes);
  Future<void> close();
}
