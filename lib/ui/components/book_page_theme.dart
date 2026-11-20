import 'package:flutter/material.dart';

import '../theme.dart';

/// Detail, directory and source picker use neutral UI, not tinted reader paper.
/// A manually selected night paper stays dark even on a light system.
ThemeData bookPageTheme(BuildContext context, {required bool night}) {
  final base = appTheme(night ? Brightness.dark : context.appColors.brightness);
  return base.copyWith(
    appBarTheme: base.appBarTheme.copyWith(
      scrolledUnderElevation: 0,
      titleTextStyle: base.appBarTheme.titleTextStyle?.copyWith(fontSize: 17),
    ),
  );
}
