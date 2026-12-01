import 'package:material_ui/material_ui.dart';

/// 当前白色主题的共享色值，保持桌面和窄屏使用相同的黑白视觉。
abstract final class AppColors {
  static const background = Colors.white;
  static const chrome = Color(0xFFF5F5F5);
  static const hover = Color(0xFFF2F2F2);
  static const selected = Color(0xFFE6E6E6);
  static const border = Color(0xFFE0E0E0);
  static const text = Color(0xFF181818);
  static const muted = Color(0xFF666666);
}

/// 集中定义常用中文字体与控件尺寸；持久化主题选择将在设置阶段接入。
abstract final class AppTheme {
  static ThemeData get light => ThemeData(
    fontFamily: 'Microsoft YaHei',
    fontFamilyFallback: const ['PingFang SC', 'Noto Sans CJK SC', 'sans-serif'],
    colorScheme: const ColorScheme.light(
      primary: AppColors.text,
      onPrimary: Colors.white,
      secondary: AppColors.text,
      onSecondary: Colors.white,
      secondaryContainer: AppColors.selected,
      onSecondaryContainer: AppColors.text,
      surface: Colors.white,
      onSurface: AppColors.text,
      onSurfaceVariant: AppColors.muted,
      surfaceTint: Colors.transparent,
      outline: AppColors.border,
      outlineVariant: AppColors.border,
    ),
    scaffoldBackgroundColor: AppColors.background,
    dividerColor: AppColors.border,
    textTheme: const TextTheme(
      headlineSmall: TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
      titleLarge: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
      titleMedium: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      bodyLarge: TextStyle(fontSize: 13),
      bodyMedium: TextStyle(fontSize: 12),
      bodySmall: TextStyle(fontSize: 11, color: AppColors.muted),
      labelLarge: TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.text,
        foregroundColor: Colors.white,
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        textStyle: const TextStyle(fontFamily: 'Microsoft YaHei', fontSize: 12),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.text,
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        textStyle: const TextStyle(fontFamily: 'Microsoft YaHei', fontSize: 12),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      titleTextStyle: const TextStyle(
        fontFamily: 'Microsoft YaHei',
        fontSize: 19,
        fontWeight: FontWeight.w600,
        color: AppColors.text,
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: AppColors.border,
    ),
  );
}
