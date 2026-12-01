import 'package:material_ui/material_ui.dart';

import 'app_bootstrap.dart';
import 'app_theme.dart';

/// 应用根组件，集中设置主题、标题与启动页。
class NetPouchApp extends StatelessWidget {
  const NetPouchApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NetPouch',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: const AppBootstrap(),
    );
  }
}
