import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/reader_settings.dart';
import '../components/design.dart';
import '../theme.dart';
import 'reader_palette.dart';

/// Keep Material's own drag handle, shape, accessibility and sizing, but theme
/// the sheet itself (not just the child inside its already-painted surface).
Future<T?> showReaderSheet<T>({
  required BuildContext context,
  required ReaderTheme preference,
  required WidgetBuilder builder,
  bool paper = true,
  bool showDragHandle = true,
  bool isScrollControlled = true,
  Color? barrierColor,
  Color? backgroundColor,
  ShapeBorder? shape,
  BoxConstraints? constraints = const BoxConstraints(maxWidth: 600),
}) {
  final labels = MaterialLocalizations.of(context);
  return Navigator.of(context).push(
    _ReaderSheetRoute<T>(
      preference: preference,
      paper: paper,
      builder: builder,
      barrierLabel: labels.scrimLabel,
      barrierOnTapHint: labels.scrimOnTapHint(labels.bottomSheetLabel),
      modalBarrierColor: barrierColor,
      showDragHandle: showDragHandle,
      isScrollControlled: isScrollControlled,
      constraints: constraints,
      backgroundColor: backgroundColor,
      shape: shape,
    ),
  );
}

class _ReaderSheetRoute<T> extends ModalBottomSheetRoute<T> {
  _ReaderSheetRoute({
    required this.preference,
    required this.paper,
    required super.builder,
    required super.barrierLabel,
    required super.barrierOnTapHint,
    required super.modalBarrierColor,
    required super.showDragHandle,
    required super.isScrollControlled,
    required super.constraints,
    required super.backgroundColor,
    required super.shape,
  });

  final ReaderTheme preference;
  final bool paper;
  static final _nightBarrier = appTheme(
    Brightness.dark,
  ).bottomSheetTheme.modalBarrierColor;

  // Navigator rebuilds its barriers when an inherited theme changes. Keep an
  // explicit scrim (e.g. transparent) independent of both system and paper.
  @override
  Color get barrierColor {
    if (modalBarrierColor case final color?) return color;
    final theme = Theme.of(navigator!.context);
    if (preference == ReaderTheme.dark && theme.brightness != Brightness.dark) {
      return _nightBarrier ?? super.barrierColor;
    }
    return theme.bottomSheetTheme.modalBarrierColor ?? super.barrierColor;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _ReaderSheetAppearance(
      preference: preference,
      paper: paper,
      child: super.buildPage(context, animation, secondaryAnimation),
    );
  }
}

class _ReaderSheetAppearance extends StatelessWidget {
  const _ReaderSheetAppearance({
    required this.preference,
    required this.paper,
    required this.child,
  });
  final ReaderTheme preference;
  final bool paper;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = ReaderPalette.effective(context, preference);
    final base = appTheme(palette.brightness);
    final surface = paper ? palette.background : base.scaffoldBackgroundColor;
    final theme = !paper
        ? base
        : base.copyWith(
            iconTheme: IconThemeData(color: palette.ink),
            scaffoldBackgroundColor: surface,
            bottomSheetTheme: base.bottomSheetTheme.copyWith(
              modalBackgroundColor: surface,
            ),
            dividerTheme: DividerThemeData(
              color: palette.ink.withValues(alpha: .12),
              space: 1,
            ),
            listTileTheme: ListTileThemeData(
              iconColor: palette.ink,
              textColor: palette.ink,
              subtitleTextStyle: TextStyle(color: palette.muted, fontSize: 12),
            ),
            textTheme: base.textTheme.apply(
              bodyColor: palette.ink,
              displayColor: palette.ink,
            ),
            extensions: [
              ...base.extensions.values.where((e) => e is! ChromeColors),
              ChromeColors(
                ink: palette.ink,
                muted: palette.muted,
                surface: surface,
              ),
            ],
          );
    return Theme(
      data: theme,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: appSystemBars(
          palette.brightness,
        ).copyWith(systemNavigationBarColor: surface),
        child: ReaderDialogAppearance(preference: preference, child: child),
      ),
    );
  }
}

/// Material captures inherited themes on push. Re-resolve a captured sheet
/// theme in nested dialogs rather than freezing the brightness at push time.
class ReaderDialogAppearance extends InheritedTheme {
  const ReaderDialogAppearance({
    super.key,
    required this.preference,
    required super.child,
  });
  final ReaderTheme preference;

  @override
  Widget wrap(BuildContext context, Widget child) => Builder(
    builder: (context) {
      final inherited = Theme.of(context);
      final brightness = ReaderPalette.effective(
        context,
        preference,
      ).brightness;
      return Theme(
        data: inherited.brightness == brightness
            ? inherited
            : appTheme(brightness),
        child: child,
      );
    },
  );

  @override
  bool updateShouldNotify(ReaderDialogAppearance oldWidget) =>
      preference != oldWidget.preference;
}
