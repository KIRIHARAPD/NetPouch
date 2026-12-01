/// 首版支持单个顺序区段，拒绝多区段和后缀区段，不进行隐式格式猜测。
class ByteRange {
  const ByteRange(this.start, this.end, this.total);
  final int start;
  final int end;
  final int total;
  int get length => end - start + 1;
  String get contentRange => 'bytes $start-$end/$total';

  static ByteRange? parseRequest(String value, int total) {
    final match = RegExp(r'^bytes=([0-9]+)-([0-9]*)$').firstMatch(value);
    if (match == null || total <= 0) return null;
    final start = int.tryParse(match[1]!);
    final requestedEnd = match[2]!.isEmpty
        ? total - 1
        : int.tryParse(match[2]!);
    if (start == null ||
        requestedEnd == null ||
        start >= total ||
        requestedEnd < start) {
      return null;
    }
    return ByteRange(
      start,
      requestedEnd >= total ? total - 1 : requestedEnd,
      total,
    );
  }
}
