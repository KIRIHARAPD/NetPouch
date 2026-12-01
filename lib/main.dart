import 'package:material_ui/material_ui.dart';

import 'app/app.dart';

/// Flutter 入口；持久化与网络启动交给 AppBootstrap，避免在入口堆放业务。
void main() {
  runApp(const NetPouchApp());
}
