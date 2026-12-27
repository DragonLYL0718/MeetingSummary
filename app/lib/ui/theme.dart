import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';

/// Design tokens mirrored from the Figma "Color" variables (Light / Dark modes).
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.page,
    required this.canvas,
    required this.subtle,
    required this.selected,
    required this.inverse,
    required this.border,
    required this.borderStrong,
    required this.text1,
    required this.text2,
    required this.text3,
    required this.onBrand,
    required this.brand,
    required this.accent,
    required this.record,
    required this.recordSoft,
    required this.amber,
    required this.amberSoft,
    required this.onAmberSoft,
    required this.green,
    required this.greenSoft,
    required this.blueSoft,
    required this.projectBlue,
    required this.violet,
    required this.glassFill,
    required this.glassStrong,
    required this.glassHighlight,
    required this.glassEdge,
    required this.shadow,
    required this.dialog,
    required this.scrim,
    required this.hover,
  });

  final Color page, canvas, subtle, selected, inverse, border, borderStrong;
  final Color text1, text2, text3, onBrand, brand, accent;
  final Color record, recordSoft, amber, amberSoft, onAmberSoft, green, greenSoft, blueSoft;
  final Color projectBlue, violet;
  final Color glassFill, glassStrong, glassHighlight, glassEdge, shadow;
  final Color dialog, scrim, hover;

  static const light = AppColors(
    page: Color(0xFFF3F7F9),
    canvas: Color(0xFFFFFFFF),
    subtle: Color(0xFFEDF4F6),
    selected: Color(0xFFDDF0F4),
    inverse: Color(0xFF13242E),
    border: Color(0xFFDCE4E7),
    borderStrong: Color(0xFFB1C1C8),
    text1: Color(0xFF13242E),
    text2: Color(0xFF485861),
    text3: Color(0xFF6A7981),
    onBrand: Color(0xFFFFFFFF),
    brand: Color(0xFF00708A),
    accent: Color(0xFF0090A9),
    record: Color(0xFFE0352F),
    recordSoft: Color(0xFFFCE9E8),
    amber: Color(0xFFE08600),
    amberSoft: Color(0xFFFFF2DC),
    onAmberSoft: Color(0xFF754600),
    green: Color(0xFF1C8742),
    greenSoft: Color(0xFFE2F3E8),
    blueSoft: Color(0xFFE3F2F5),
    projectBlue: Color(0xFF4F7BE8),
    violet: Color(0xFF8E51FF),
    glassFill: Color(0x9EFFFFFF),
    glassStrong: Color(0xD1FFFFFF),
    glassHighlight: Color(0xF2FFFFFF),
    glassEdge: Color(0x1A13242E),
    shadow: Color(0x1413242E),
    dialog: Color(0xF5FFFFFF),
    scrim: Color(0x2413242E),
    hover: Color(0x0D13242E),
  );

  static const dark = AppColors(
    page: Color(0xFF10141B),
    canvas: Color(0xFF1C232E),
    subtle: Color(0xFF252F3D),
    selected: Color(0xFF1F4651),
    inverse: Color(0xFFEDF2F8),
    border: Color(0xFF364150),
    borderStrong: Color(0xFF788A9E),
    text1: Color(0xFFEDF2F8),
    text2: Color(0xFFB7C4D4),
    text3: Color(0xFFA0AFC2),
    onBrand: Color(0xFF0B1921),
    brand: Color(0xFF72DCE3),
    accent: Color(0xFF58C6D3),
    record: Color(0xFFFF8076),
    recordSoft: Color(0xFF492A32),
    amber: Color(0xFFFFC471),
    amberSoft: Color(0xFF413220),
    onAmberSoft: Color(0xFFFFD08A),
    green: Color(0xFF76D6A1),
    greenSoft: Color(0xFF1C3B32),
    blueSoft: Color(0xFF1C3744),
    projectBlue: Color(0xFF92B2FF),
    violet: Color(0xFFBA9CFF),
    glassFill: Color(0xD11B2330),
    glassStrong: Color(0xEB303D4C),
    glassHighlight: Color(0x12FFFFFF),
    glassEdge: Color(0x29D1E2F5),
    shadow: Color(0x33000000),
    dialog: Color(0xFA232C39),
    scrim: Color(0x9905080E),
    hover: Color(0x12FFFFFF),
  );

  /// Project colour palette, indexed by Projects.color.
  List<Color> get projectColors => [green, accent, amber, projectBlue, violet, record];
  Color project(int i) => projectColors[i % projectColors.length];

  @override
  AppColors copyWith() => this;

  @override
  AppColors lerp(AppColors? other, double t) => t < 0.5 ? this : (other ?? this);
}

/// Space reserved for the macOS traffic lights. Keeping it in full screen
/// avoids shifting controls when MainFlutterWindow hides its toolbar.
double get macTitlebar => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS ? 52 : 0;

/// Extra top padding for desktop pages so their first row clears the title bar.
double get contentTopInset => macTitlebar > 0 ? macTitlebar - 24 : 0;

extension Tokens on BuildContext {
  AppColors get c => Theme.of(this).extension<AppColors>()!;
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
  bool get isDesktop {
    final size = MediaQuery.sizeOf(this);
    // Keep the compact navigation on landscape iPhones and short iPad windows.
    return size.width >= 860 && (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS || size.height >= 540);
  }
}

const sansFallback = ['PingFang SC', 'Noto Sans SC', 'Microsoft YaHei', 'Hiragino Sans GB', 'sans-serif'];
const monoFamily = 'JetBrains Mono';
const monoFallback = ['SF Mono', 'Menlo', 'Consolas', 'Roboto Mono', 'monospace', ...sansFallback];

/// Type ramp from the Figma text styles.
class TStyle {
  static TextStyle display(BuildContext c) =>
      TextStyle(fontSize: 30, height: 38 / 30, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: c.c.text1);
  static TextStyle title(BuildContext c) =>
      TextStyle(fontSize: 20, height: 28 / 20, fontWeight: FontWeight.w700, letterSpacing: -0.1, color: c.c.text1);
  static TextStyle heading(BuildContext c) =>
      TextStyle(fontSize: 16, height: 24 / 16, fontWeight: FontWeight.w600, color: c.c.text1);
  static TextStyle body(BuildContext c) => TextStyle(fontSize: 14, height: 22 / 14, color: c.c.text1);
  static TextStyle bodyStrong(BuildContext c) =>
      TextStyle(fontSize: 14, height: 22 / 14, fontWeight: FontWeight.w600, color: c.c.text1);
  static TextStyle caption(BuildContext c) => TextStyle(fontSize: 12, height: 18 / 12, color: c.c.text2);
  static TextStyle transcript(BuildContext c) => TextStyle(fontSize: 15, height: 25 / 15, color: c.c.text1);
  static TextStyle mono(BuildContext c, {double size = 12, Color? color}) => TextStyle(
    fontFamily: monoFamily,
    fontFamilyFallback: monoFallback,
    fontSize: size,
    height: 1.5,
    color: color ?? c.c.text3,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

/// The old page fades out before the new one fades in, so translucent pages never show through each other.
class FadeThroughPageTransitionsBuilder extends PageTransitionsBuilder {
  const FadeThroughPageTransitionsBuilder();

  static final _in = CurveTween(curve: const Interval(0.3, 1, curve: Curves.easeOutCubic));
  static final _out = CurveTween(curve: const Interval(0, 0.3, curve: Curves.easeIn));
  static final _slide = Tween(begin: const Offset(0.02, 0), end: Offset.zero).chain(_in);

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) =>
      FadeTransition(
        opacity: ReverseAnimation(secondaryAnimation.drive(_out)),
        child: FadeTransition(
          opacity: animation.drive(_in),
          child: SlideTransition(position: animation.drive(_slide), child: child),
        ),
      );
}

ThemeData buildTheme(Brightness b) {
  final c = b == Brightness.light ? AppColors.light : AppColors.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: c.accent,
    brightness: b,
    primary: c.brand,
    onPrimary: c.onBrand,
    surface: c.canvas,
    onSurface: c.text1,
    error: c.record,
  );
  OutlineInputBorder border(Color col, [double w = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: col, width: w),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: b,
    colorScheme: scheme,
    scaffoldBackgroundColor: c.page,
    pageTransitionsTheme: PageTransitionsTheme(builders: {for (final p in TargetPlatform.values) p: const FadeThroughPageTransitionsBuilder()}),
    fontFamilyFallback: sansFallback,
    extensions: [c],
    splashFactory: NoSplash.splashFactory,
    hoverColor: c.hover,
    highlightColor: c.hover,
    focusColor: c.hover,
    dividerColor: c.border,
    dividerTheme: DividerThemeData(color: c.border, space: 1, thickness: 1),
    textSelectionTheme: TextSelectionThemeData(cursorColor: c.brand, selectionColor: c.accent.withValues(alpha: 0.25)),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: b == Brightness.dark ? c.page : c.canvas,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      hintStyle: TextStyle(color: c.text3, fontSize: 14),
      border: border(c.borderStrong),
      enabledBorder: border(c.borderStrong),
      focusedBorder: border(c.brand, 1.5),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      side: BorderSide(color: c.borderStrong, width: 1.5),
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? c.brand : Colors.transparent),
      checkColor: WidgetStatePropertyAll(c.onBrand),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStatePropertyAll(c.canvas),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? c.brand : c.borderStrong),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.canvas,
      surfaceTintColor: Colors.transparent,
      barrierColor: c.scrim,
      elevation: 20,
      shadowColor: c.shadow.withValues(alpha: (c.shadow.a * 3).clamp(0, 1)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26), side: BorderSide(color: c.glassEdge)),
    ),
    bottomSheetTheme: BottomSheetThemeData(modalBarrierColor: c.scrim),
    popupMenuTheme: PopupMenuThemeData(
      color: c.canvas,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.border)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.inverse,
      contentTextStyle: TextStyle(color: c.page, fontSize: 14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: c.inverse, borderRadius: BorderRadius.circular(8)),
      textStyle: TextStyle(color: c.page, fontSize: 12),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(c.borderStrong.withValues(alpha: 0.6)),
      radius: const Radius.circular(8),
    ),
  );
}
