import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Design tokens mirrored from `docs/阅读助手_完整设计稿.html`.
///
/// The design draft is the single visual reference for the refactor, so the
/// values below are transcribed from its `:root` variables instead of being
/// picked by hand. Names keep the historical `AppColors` spelling so the rest
/// of the UI does not have to be renamed for a colour change.
class AppColors {
  /// Primary action / selected state.
  static const blue = Color(0xFF2878F0);

  /// Titles and body text.
  static const ink = Color(0xFF23262C);

  /// Secondary text, captions, placeholders.
  static const muted = Color(0xFF858B96);

  /// Dividers and borders.
  static const line = Color(0xFFEDF0F3);

  /// Page background.
  static const background = Color(0xFFF3F4F6);

  /// Tinted blue used by selected chips and soft highlights.
  static const softBlue = Color(0xFFEDF4FF);

  /// Soft panel behind the shelf continue-card and the profile stats card.
  static const panel = Color(0xFFF5F7FA);

  /// Reader paper theme background.
  static const paper = Color(0xFFF6F3EC);

  /// Reader night theme background; body text is [nightInk].
  static const night = Color(0xFF202225);
  static const nightInk = Color(0xFFC3C0B8);

  /// Eye-comfort reader background.
  static const green = Color(0xFF4A8B74);
  static const softGreen = Color(0xFFEAF2E6);
}

/// Shared geometry taken from the draft: buttons use a 10 px radius, light
/// cards 12 px, bottom sheets 22 px, and interactive icon targets 44 px.
class AppRadii {
  static const button = 10.0;
  static const card = 12.0;
  static const sheet = 22.0;
  static const pill = 999.0;
}

class AppSpacing {
  /// Phone layouts use the draft `.pad` gutter of 25.
  ///
  /// Wide layouts keep a larger gutter so the existing sidebar shell does not
  /// stretch the 390-wide phone frame across the desktop.
  static const page = 25.0;
  static const pageWide = 40.0;
}

/// Neutral application surfaces and legible foregrounds; never recolor book art
/// or overwrite the separate paper palette stored in reading preferences.
final class AppPalette {
  const AppPalette(this.brightness);
  final Brightness brightness;
  bool get isDark => brightness == Brightness.dark;
  Color get surface => isDark ? const Color(0xFF18191B) : Colors.white;
  Color get background =>
      isDark ? const Color(0xFF141516) : AppColors.background;
  Color get panel => isDark ? const Color(0xFF242628) : AppColors.panel;
  Color get ink => isDark ? const Color(0xFFEBECEE) : AppColors.ink;
  Color get muted => isDark ? const Color(0xFFB0B3B8) : AppColors.muted;
  Color get line => isDark ? const Color(0xFF3B3D41) : AppColors.line;
  Color get blue => isDark ? const Color(0xFF91B9FF) : AppColors.blue;
  Color get softBlue => isDark ? const Color(0xFF253347) : AppColors.softBlue;
  Color get onPrimary => isDark ? const Color(0xFF10223A) : Colors.white;
  Color get green => isDark ? const Color(0xFF94C9B6) : AppColors.green;
  Color get softGreen => isDark ? const Color(0xFF20342D) : AppColors.softGreen;
  Color get positive => green;
  Color get danger =>
      isDark ? const Color(0xFFFFACA9) : const Color(0xFFB54444);
  Color get warning =>
      isDark ? const Color(0xFFE5C28F) : const Color(0xFF88652D);

  static const light = AppPalette(Brightness.light);
  static const dark = AppPalette(Brightness.dark);
  static AppPalette of(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;
}

/// Resolve at build time, including inside sheets with their own reader theme.
extension AppAppearance on BuildContext {
  AppPalette get appColors => AppPalette.of(Theme.of(this).brightness);

  /// Keep a draft-specific daylight tint, with a semantic night counterpart.
  Color appTone(Color light, Color dark) => appColors.isDark ? dark : light;
}

/// Both Material themes keep the same typography and geometry; only paint and
/// platform bar contrast change when the system brightness changes.
ThemeData appTheme([Brightness brightness = Brightness.light]) {
  final palette = AppPalette.of(brightness);
  return ThemeData(
    brightness: brightness,
    useMaterial3: true,
    fontFamily: 'NotoSansSC',
    colorScheme:
        ColorScheme.fromSeed(
          brightness: brightness,
          seedColor: AppColors.blue,
          surface: palette.surface,
        ).copyWith(
          primary: palette.blue,
          onPrimary: palette.onPrimary,
          onSurface: palette.ink,
          onSurfaceVariant: palette.muted,
        ),
    // The grey draft canvas surrounds the phone; its actual pages are white.
    scaffoldBackgroundColor: palette.surface,
    textTheme: TextTheme(
      headlineLarge: TextStyle(
        fontSize: 28,
        height: 1.3,
        fontWeight: FontWeight.w700,
        color: palette.ink,
      ),
      headlineMedium: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w600,
        color: palette.ink,
      ),
      titleLarge: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: palette.ink,
      ),
      titleMedium: TextStyle(
        fontSize: 16,
        height: 1.5,
        fontWeight: FontWeight.w600,
        color: palette.ink,
      ),
      bodyLarge: TextStyle(fontSize: 16, height: 1.7, color: palette.ink),
      bodyMedium: TextStyle(fontSize: 14, height: 1.65, color: palette.ink),
      bodySmall: TextStyle(fontSize: 12, height: 1.5, color: palette.muted),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      systemOverlayStyle: appSystemBars(brightness),
      elevation: 0,
      centerTitle: true,
      foregroundColor: palette.ink,
      titleTextStyle: TextStyle(
        fontFamily: 'NotoSansSC',
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: palette.ink,
      ),
    ),
    dividerTheme: DividerThemeData(color: palette.line, space: 1),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: palette.surface,
      hintStyle: TextStyle(color: palette.muted, fontSize: 14),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.card),
        borderSide: BorderSide(color: palette.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.card),
        borderSide: BorderSide(color: palette.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.card),
        borderSide: BorderSide(color: palette.blue, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: palette.blue,
        foregroundColor: palette.onPrimary,
        minimumSize: const Size(44, 48),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        textStyle: const TextStyle(
          fontFamily: 'NotoSansSC',
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.button),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(44, 44),
        foregroundColor: palette.ink,
        side: BorderSide(color: palette.line),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.button),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: palette.blue,
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        textStyle: const TextStyle(
          fontFamily: 'NotoSansSC',
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.button),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      modalBarrierColor: palette.isDark
          ? Colors.black54
          : const Color(0x3D171C23),
      dragHandleColor: palette.isDark ? palette.muted : const Color(0xFFD9DEE6),
      dragHandleSize: const Size(32, 4),
      showDragHandle: true,
    ),
  );
}

/// Keep platform icons readable even on routes with no Material app bar.
SystemUiOverlayStyle appSystemBars(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  return (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
      .copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: AppPalette.of(brightness).surface,
        systemNavigationBarIconBrightness: dark
            ? Brightness.light
            : Brightness.dark,
      );
}
