import 'package:flutter/material.dart';

/// CobLux 语义色令牌：浅色为默认方案，深色由用户全局选择；
/// 两种主题共享布局、控件与语义，仅色值不同。对比度按 4.5:1 目标选取。
class CobLuxColors extends ThemeExtension<CobLuxColors> {
  const CobLuxColors({
    required this.bg,
    required this.card,
    required this.cardBorder,
    required this.textMain,
    required this.textSub,
    required this.accent,
    required this.warm,
    required this.warnBg,
    required this.warnText,
    required this.errorBannerText,
    required this.errorBg,
    required this.infoBg,
    required this.stepBg,
    required this.trackInactive,
  });

  final Color bg;
  final Color card;
  final Color cardBorder;
  final Color textMain;
  final Color textSub;
  final Color accent;
  final Color warm;
  final Color warnBg;
  final Color warnText;
  final Color errorBannerText;
  final Color errorBg;
  final Color infoBg;
  final Color stepBg;
  final Color trackInactive;

  static const dark = CobLuxColors(
    bg: Color(0xFF101112),
    card: Color(0xFF1E2022),
    cardBorder: Color(0xFF333639),
    textMain: Color(0xFFF8F7F4),
    textSub: Color(0xFFB3B4B6),
    accent: Color(0xFFFFCA62),
    warm: Color(0xFFFFCE7A),
    warnBg: Color(0xFF2E2718),
    warnText: Color(0xFFFFCE7A),
    errorBannerText: Color(0xFFFFB4AB),
    errorBg: Color(0xFF38211F),
    infoBg: Color(0xFF373127),
    stepBg: Color(0xFF282A2C),
    trackInactive: Color(0xFF333639),
  );

  static const light = CobLuxColors(
    bg: Color(0xFFF5F5F2),
    card: Color(0xFFFFFFFF),
    cardBorder: Color(0xFFE4E4DF),
    textMain: Color(0xFF1B1C1D),
    textSub: Color(0xFF626460),
    accent: Color(0xFF202122),
    warm: Color(0xFF8A5204),
    warnBg: Color(0xFFFAF0DB),
    warnText: Color(0xFF7A5410),
    errorBannerText: Color(0xFFA8352A),
    errorBg: Color(0xFFFAE9E6),
    infoBg: Color(0xFFFFF0CD),
    stepBg: Color(0xFFF1F1ED),
    trackInactive: Color(0xFFE2E2DD),
  );

  @override
  CobLuxColors copyWith({
    Color? bg,
    Color? card,
    Color? cardBorder,
    Color? textMain,
    Color? textSub,
    Color? accent,
    Color? warm,
    Color? warnBg,
    Color? warnText,
    Color? errorBannerText,
    Color? errorBg,
    Color? infoBg,
    Color? stepBg,
    Color? trackInactive,
  }) => CobLuxColors(
    bg: bg ?? this.bg,
    card: card ?? this.card,
    cardBorder: cardBorder ?? this.cardBorder,
    textMain: textMain ?? this.textMain,
    textSub: textSub ?? this.textSub,
    accent: accent ?? this.accent,
    warm: warm ?? this.warm,
    warnBg: warnBg ?? this.warnBg,
    warnText: warnText ?? this.warnText,
    errorBannerText: errorBannerText ?? this.errorBannerText,
    errorBg: errorBg ?? this.errorBg,
    infoBg: infoBg ?? this.infoBg,
    stepBg: stepBg ?? this.stepBg,
    trackInactive: trackInactive ?? this.trackInactive,
  );

  @override
  CobLuxColors lerp(ThemeExtension<CobLuxColors>? other, double t) {
    if (other is! CobLuxColors) return this;
    return CobLuxColors(
      bg: Color.lerp(bg, other.bg, t)!,
      card: Color.lerp(card, other.card, t)!,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t)!,
      textMain: Color.lerp(textMain, other.textMain, t)!,
      textSub: Color.lerp(textSub, other.textSub, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      warm: Color.lerp(warm, other.warm, t)!,
      warnBg: Color.lerp(warnBg, other.warnBg, t)!,
      warnText: Color.lerp(warnText, other.warnText, t)!,
      errorBannerText: Color.lerp(errorBannerText, other.errorBannerText, t)!,
      errorBg: Color.lerp(errorBg, other.errorBg, t)!,
      infoBg: Color.lerp(infoBg, other.infoBg, t)!,
      stepBg: Color.lerp(stepBg, other.stepBg, t)!,
      trackInactive: Color.lerp(trackInactive, other.trackInactive, t)!,
    );
  }
}

ThemeData cobluxTheme(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final cx = isDark ? CobLuxColors.dark : CobLuxColors.light;
  final scheme = isDark
      ? ColorScheme.dark(
          primary: cx.accent,
          onPrimary: const Color(0xFF211B10),
          secondary: const Color(0xFFE2CEAA),
          onSecondary: const Color(0xFF3D3324),
          secondaryContainer: cx.infoBg,
          onSecondaryContainer: cx.accent,
          tertiary: const Color(0xFFB3DCC9),
          error: cx.errorBannerText,
          onError: const Color(0xFF4A1410),
          surface: cx.bg,
          onSurface: cx.textMain,
          onSurfaceVariant: cx.textSub,
          surfaceContainerLowest: cx.bg,
          surfaceContainerLow: cx.card,
          surfaceContainer: cx.card,
          surfaceContainerHigh: cx.card,
          surfaceContainerHighest: cx.card,
          outline: const Color(0xFF737578),
          outlineVariant: cx.cardBorder,
        )
      : ColorScheme.light(
          primary: cx.accent,
          onPrimary: const Color(0xFFFFFFFF),
          secondary: const Color(0xFF77531F),
          onSecondary: const Color(0xFFFFFFFF),
          secondaryContainer: cx.infoBg,
          onSecondaryContainer: cx.accent,
          tertiary: const Color(0xFF40705E),
          error: cx.errorBannerText,
          onError: const Color(0xFFFFFFFF),
          surface: cx.bg,
          onSurface: cx.textMain,
          onSurfaceVariant: cx.textSub,
          surfaceContainerLowest: cx.bg,
          surfaceContainerLow: cx.card,
          surfaceContainer: cx.card,
          surfaceContainerHigh: cx.infoBg,
          surfaceContainerHighest: cx.card,
          outline: const Color(0xFFC3C4BE),
          outlineVariant: cx.cardBorder,
        );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: 'Noto Sans SC',
    colorScheme: scheme,
    scaffoldBackgroundColor: cx.bg,
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: cx.card,
      surfaceTintColor: Colors.transparent,
      height: 70,
      elevation: 0,
      indicatorColor: isDark
          ? const Color(0xFF3E3423)
          : const Color(0xFFFFD275),
      indicatorShape: const StadiumBorder(),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? cx.accent : cx.textSub,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          color: states.contains(WidgetState.selected) ? cx.accent : cx.textSub,
          fontSize: 11,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w600
              : FontWeight.w400,
        ),
      ),
    ),
    appBarTheme: AppBarTheme(
      titleTextStyle: TextStyle(
        fontFamily: 'Noto Sans SC',
        fontSize: 19,
        fontWeight: FontWeight.w700,
        color: cx.textMain,
      ),
      centerTitle: false,
      scrolledUnderElevation: 0,
      backgroundColor: cx.bg,
      foregroundColor: cx.textMain,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    listTileTheme: ListTileThemeData(
      iconColor: cx.textSub,
      textColor: cx.textMain,
      titleTextStyle: TextStyle(
        fontFamily: 'Noto Sans SC',
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: cx.textMain,
      ),
      minLeadingWidth: 24,
      horizontalTitleGap: 14,
    ),
    dividerTheme: DividerThemeData(color: cx.cardBorder, thickness: 0.75),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: cx.card,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: cx.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: cx.cardBorder),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    ),
    dividerColor: cx.cardBorder,
    sliderTheme: SliderThemeData(
      trackHeight: 10,
      tickMarkShape: SliderTickMarkShape.noTickMark,
      thumbShape: const StudioThumb(),
      activeTrackColor: cx.accent,
      inactiveTrackColor: cx.trackInactive,
      thumbColor: cx.accent,
      overlayColor: cx.accent.withValues(alpha: 0.15),
    ),
    extensions: [cx],
  );
}

class StudioThumb extends RoundSliderThumbShape {
  const StudioThumb() : super(enabledThumbRadius: 12, disabledThumbRadius: 11);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final radius = 11.0 + activationAnimation.value * 1.5;
    final canvas = context.canvas;
    canvas.drawCircle(
      center + const Offset(0, 2),
      radius + 1,
      Paint()
        ..color = const Color(0x35000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    canvas.drawCircle(center, radius, Paint()..color = Colors.white);
    canvas.drawCircle(
      center,
      radius - 3.5,
      Paint()
        ..color = Color.lerp(
          const Color(0xFFB1B2B3),
          sliderTheme.thumbColor ?? Colors.black,
          enableAnimation.value,
        )!,
    );
  }
}
