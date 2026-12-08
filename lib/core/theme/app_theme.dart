import 'package:flutter/material.dart';

/// ─────────────────────────────────────────────────────────────
/// 设计 Token · 水獭管家
/// 暖橘色系（warm tangerine）：保留水獭暖色基因，提亮为更有活力的橘调。
/// 所有页面共用同一套色彩 / 排版 / 间距 / 圆角 / 阴影语言。
/// ─────────────────────────────────────────────────────────────
class AppColors {
  AppColors._();

  /// 品牌主色 · 暖橘（比旧的 #DD8A4E 更明亮饱和）
  static const seed = Color(0xFFF08A3C);
  static const seedDeep = Color(0xFFD96E1E);
  static const seedLight = Color(0xFFFFB877);

  /// 语义色
  static const success = Color(0xFF16A34A);
  static const warning = Color(0xFFF5A524);
  static const danger = Color(0xFFEF4444);
  static const info = Color(0xFF3B82F6);

  /// 财务语义色（中国惯例：收入红、支出绿）
  static const income = Color(0xFFEF4444);
  static const expense = Color(0xFF16A34A);

  /// 品牌渐变（头部 / 强调卡片用）
  static const gradientStart = Color(0xFFF7A04C);
  static const gradientEnd = Color(0xFFEC7730);

  static const lightBg = Color(0xFFFBF9F6);
  static const darkBg = Color(0xFF14161A);

  /// 热力图 5 阶（暖色梯度，和品牌色一致）
  static const heatScale = <Color>[
    Color(0xFFF1F0EE),
    Color(0xFFFFE0BE),
    Color(0xFFFFB877),
    Color(0xFFF08A3C),
    Color(0xFFC25E16),
  ];

  /// 可选主题色（新建习惯用）
  static const palette = <Color>[
    Color(0xFFF08A3C), // 暖橘（品牌）
    Color(0xFF0EA5E9), // 天蓝
    Color(0xFF8B5CF6), // 紫
    Color(0xFFF5A524), // 琥珀
    Color(0xFFEF4444), // 红
    Color(0xFFEC4899), // 粉
    Color(0xFF14B8A6), // 青
    Color(0xFF6366F1), // 靛
    Color(0xFF84CC16), // 青柠
    Color(0xFF64748B), // 石板灰
  ];

  static Color heat(int level) => heatScale[level.clamp(0, 4)];
}

/// 圆角 token（8pt 体系）
class AppRadius {
  AppRadius._();
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 20;
  static const double xl = 24;
  static const double pill = 999;
}

/// 间距 token（4pt 基准网格）
class AppSpacing {
  AppSpacing._();
  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 20;
  static const double xl = 24;
  static const double xxl = 32;
}

/// 阴影 token（克制的一两层精准阴影，不堆叠）
class AppShadows {
  AppShadows._();

  static List<BoxShadow> soft(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (isDark) {
      return const [
        BoxShadow(color: Color(0x40000000), blurRadius: 16, offset: Offset(0, 6)),
      ];
    }
    return [
      BoxShadow(
        color: AppColors.seedDeep.withValues(alpha: 0.06),
        blurRadius: 16,
        offset: const Offset(0, 6),
      ),
      BoxShadow(
        color: Colors.black.withValues(alpha: 0.04),
        blurRadius: 4,
        offset: const Offset(0, 2),
      ),
    ];
  }

  static List<BoxShadow> raised(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (isDark) {
      return const [
        BoxShadow(color: Color(0x66000000), blurRadius: 24, offset: Offset(0, 10)),
      ];
    }
    return [
      BoxShadow(
        color: Colors.black.withValues(alpha: 0.10),
        blurRadius: 24,
        offset: const Offset(0, 10),
      ),
    ];
  }
}

class AppTheme {
  AppTheme._();

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.seed,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.vibrant,
    );
    final isDark = brightness == Brightness.dark;
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: brightness,
      scaffoldBackgroundColor: isDark ? AppColors.darkBg : AppColors.lightBg,
      splashFactory: InkSparkle.splashFactory,
      visualDensity: VisualDensity.standard,
    );

    final surface = isDark ? const Color(0xFF1E2128) : Colors.white;
    final borderColor = isDark ? const Color(0xFF32363F) : const Color(0xFFEDE7E0);
    final textOnSurface = isDark ? const Color(0xFFF3F0EC) : const Color(0xFF211D19);

    return base.copyWith(
      // ── 排版层级：字号收敛、字重克制（w500/w600/w700 三档）──
      textTheme: _textTheme(base.textTheme, textOnSurface),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          side: BorderSide(color: borderColor),
        ),
      ),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: isDark ? AppColors.darkBg : AppColors.lightBg,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: textOnSurface,
          letterSpacing: -0.3,
        ),
        iconTheme: IconThemeData(color: textOnSurface),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 50),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          elevation: 0,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(0, 50),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 50),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          side: BorderSide(color: borderColor),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? const Color(0xFF1E2128) : const Color(0xFFFDFBF9),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        hintStyle: TextStyle(color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
        border: _outline(borderColor),
        enabledBorder: _outline(borderColor),
        focusedBorder: _outline(scheme.primary, width: 1.8),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
          selectedBackgroundColor: scheme.primaryContainer,
          selectedForegroundColor: scheme.onPrimaryContainer,
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.xs)),
        side: BorderSide(color: borderColor),
        labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
      ),
      listTileTheme: ListTileThemeData(
        minVerticalPadding: 10,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
      ),
      dividerTheme: DividerThemeData(color: borderColor, space: 1, thickness: 1),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: AppColors.seed,
        foregroundColor: Colors.white,
        elevation: 3,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.lg)),
        elevation: 0,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
        ),
        elevation: 0,
      ),
    );
  }

  static OutlineInputBorder _outline(Color color, {double width = 1}) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        borderSide: BorderSide(color: color, width: width),
      );

  static TextTheme _textTheme(TextTheme base, Color color) {
    return base.copyWith(
      displayLarge: base.displayLarge?.copyWith(fontWeight: FontWeight.w700, color: color, letterSpacing: -1),
      displayMedium: base.displayMedium?.copyWith(fontWeight: FontWeight.w700, color: color, letterSpacing: -0.8),
      headlineLarge: base.headlineLarge?.copyWith(fontWeight: FontWeight.w700, color: color, letterSpacing: -0.5),
      headlineMedium: base.headlineMedium?.copyWith(fontWeight: FontWeight.w700, color: color, letterSpacing: -0.4),
      headlineSmall: base.headlineSmall?.copyWith(fontWeight: FontWeight.w700, color: color, letterSpacing: -0.2),
      titleLarge: base.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: color, letterSpacing: -0.3),
      titleMedium: base.titleMedium?.copyWith(fontWeight: FontWeight.w600, color: color),
      titleSmall: base.titleSmall?.copyWith(fontWeight: FontWeight.w600, color: color),
      bodyLarge: base.bodyLarge?.copyWith(color: color),
      bodyMedium: base.bodyMedium?.copyWith(color: color),
      labelLarge: base.labelLarge?.copyWith(fontWeight: FontWeight.w600),
    );
  }
}
