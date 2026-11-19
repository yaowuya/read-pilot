import 'package:flutter/material.dart';

import '../theme.dart';
import 'design.dart';

/// Detail, directory and source picker are neutral app surfaces, not tinted
/// reader paper. Only the night preference changes their surface and ink.
ThemeData bookPageTheme(BuildContext context, {required bool night}) {
  night = night || Theme.of(context).brightness == Brightness.dark;
  final base = night
      ? ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          fontFamily: 'NotoSansSC',
        )
      : appTheme();
  final surface = night ? AppColors.night : Colors.white;
  final ink = night ? const Color(0xFFE2E5EB) : AppColors.ink;
  final muted = night ? const Color(0xFFABB4C2) : AppColors.muted;
  return base.copyWith(
    colorScheme: base.colorScheme.copyWith(surface: surface, onSurface: ink),
    scaffoldBackgroundColor: surface,
    appBarTheme: base.appBarTheme.copyWith(
      centerTitle: true,
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: surface,
      foregroundColor: ink,
      titleTextStyle: TextStyle(
        fontFamily: 'NotoSansSC',
        color: ink,
        fontSize: 17,
        fontWeight: FontWeight.w600,
      ),
    ),
    extensions: [ChromeColors(ink: ink, muted: muted, surface: surface)],
  );
}
