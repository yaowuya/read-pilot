import 'package:flutter/material.dart';

import '../design_icons.dart';
import '../theme.dart';

/// Structural widgets transcribed from `docs/阅读助手_完整设计稿.html`.
///
/// The draft repeats a small set of shapes on almost every page: a page title,
/// a section label, a row with a leading icon, a pill search field, a round
/// icon button, an info note and an empty state. Every screen composes those
/// instead of re-deriving padding, radius and font size by hand, so a change
/// in the draft maps to one place here.

/// Page title row: 28 px title with up to three round actions on the right.
class LargeTitle extends StatelessWidget {
  const LargeTitle({
    super.key,
    required this.title,
    this.trailing = const <Widget>[],
    this.padding = EdgeInsets.zero,
  });

  final String title;
  final List<Widget> trailing;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: TextStyle(
                fontSize: 28,
                height: 1.25,
                fontWeight: FontWeight.w700,
                letterSpacing: -.4,
                color: context.appColors.ink,
              ),
            ),
          ),
        ),
        for (final action in trailing) ...[const SizedBox(width: 4), action],
      ],
    ),
  );
}

/// Sub-page header: back arrow, centred title and trailing actions.
class AppTopBar extends StatelessWidget implements PreferredSizeWidget {
  const AppTopBar({
    super.key,
    this.onBack,
    this.title = '',
    this.actions = const <Widget>[],
    this.bottom,
  });

  final VoidCallback? onBack;
  final String title;
  final List<Widget> actions;
  final PreferredSizeWidget? bottom;

  @override
  Size get preferredSize =>
      Size.fromHeight(55 + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) => AppBar(
    toolbarHeight: 55,
    automaticallyImplyLeading: false,
    leading: onBack == null
        ? const SizedBox.shrink()
        : CircleIconButton(
            key: const Key('topbar-back'),
            icon: DesignIcons.chevronLeft,
            tooltip: '返回',
            onPressed: onBack!,
          ),
    leadingWidth: 56,
    title: Semantics(
      header: true,
      child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    actions: [...actions, const SizedBox(width: 8)],
    bottom: bottom,
  );
}

/// Small grey caption that introduces a group of rows.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 26, 0, 9),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w400,
              color: context.appTone(
                const Color(0xFFA1A8B2),
                context.appColors.muted,
              ),
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Optional ink/surface override for sheets that should match the reader page.
class ChromeColors extends ThemeExtension<ChromeColors> {
  const ChromeColors({
    required this.ink,
    required this.muted,
    required this.surface,
  });

  final Color ink;
  final Color muted;
  final Color surface;

  static ChromeColors? maybeOf(BuildContext context) =>
      Theme.of(context).extension<ChromeColors>();

  @override
  ChromeColors copyWith({Color? ink, Color? muted, Color? surface}) =>
      ChromeColors(
        ink: ink ?? this.ink,
        muted: muted ?? this.muted,
        surface: surface ?? this.surface,
      );

  @override
  ChromeColors lerp(ThemeExtension<ChromeColors>? other, double t) => this;
}

/// A leading icon, a title with an optional second line, and a trailing slot.
///
/// Used by 我的, 设置, 详情, 发现 and 书源 so the row rhythm matches the draft.
class ListRow extends StatelessWidget {
  const ListRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailingText,
    this.trailing,
    this.onTap,
    this.iconColor,
    this.showChevron = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? trailingText;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// An explicit glyph tint; reader chrome takes precedence over it.
  final Color? iconColor;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    final chrome = ChromeColors.maybeOf(context);
    final colors = context.appColors;
    final ink = chrome?.ink ?? colors.ink;
    final muted =
        chrome?.muted ?? context.appTone(const Color(0xFF9AA2AF), colors.muted);
    final glyph =
        chrome?.muted ??
        iconColor ??
        context.appTone(const Color(0xFF747E8B), colors.muted);
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 15),
      child: Row(
        children: [
          Icon(icon, size: 20, color: glyph),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w400,
                    color: ink,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 5),
                  Text(
                    subtitle!,
                    style: TextStyle(fontSize: 11, height: 1.7, color: muted),
                  ),
                ],
              ],
            ),
          ),
          if (trailingText != null)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                trailingText!,
                style: TextStyle(
                  fontSize: 12,
                  color:
                      chrome?.muted ??
                      context.appTone(const Color(0xFFA0A8B3), colors.muted),
                ),
              ),
            ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          if (onTap != null && showChevron)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(DesignIcons.chevronRight, size: 16, color: muted),
            ),
        ],
      ),
    );
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 61),
      child: Align(alignment: Alignment.centerLeft, child: content),
    );
    if (onTap == null) return row;
    return InkWell(onTap: onTap, child: row);
  }
}

/// Flat row group matching the draft `.list-row`: transparent, full-width
/// hairline under every row except the last.
class RowCard extends StatelessWidget {
  const RowCard({super.key, required this.children, this.padding});

  final List<Widget> children;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding ?? EdgeInsets.zero,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < children.length; index++)
          DecoratedBox(
            decoration: BoxDecoration(
              border: index == children.length - 1
                  ? null
                  : Border(
                      bottom: BorderSide(
                        color: context.appTone(
                          const Color(0xFFF0F1F4),
                          context.appColors.line,
                        ),
                      ),
                    ),
            ),
            child: children[index],
          ),
      ],
    ),
  );
}

/// Icon button matching the draft's `.icon-btn`: 44 px target, bare glyph,
/// gray wash only while pressed. Selected state keeps the soft blue fill.
class CircleIconButton extends StatelessWidget {
  const CircleIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    required this.tooltip,
    this.selected = false,
    this.size = 44,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String tooltip;
  final bool selected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final chrome = ChromeColors.maybeOf(context);
    final colors = context.appColors;
    final fill = selected ? colors.softBlue : Colors.transparent;
    final glyph = selected ? colors.blue : (chrome?.ink ?? colors.ink);
    final wash = chrome == null
        ? context.appTone(const Color(0xFFEFF1F5), colors.panel)
        : chrome.ink.withValues(alpha: .12);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          color: fill,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            hoverColor: wash,
            highlightColor: wash,
            splashColor: wash,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, size: size * .5, color: glyph),
            ),
          ),
        ),
      ),
    );
  }
}

/// Search field shaped as the draft's `.search-pill`: 42 px tall, fully
/// rounded, no border colour change on focus, optional trailing widget.
class SearchPill extends StatelessWidget {
  const SearchPill({
    super.key,
    required this.hintText,
    this.controller,
    this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.autofocus = false,
    this.trailing,
    this.fieldKey,
  });

  final String hintText;
  final TextEditingController? controller;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final FocusNode? focusNode;
  final bool autofocus;
  final Widget? trailing;

  /// Key placed on the inner [TextField], so callers can target the input
  /// itself instead of the outer pill.
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) => Container(
    height: 42,
    decoration: BoxDecoration(
      color: context.appTone(const Color(0xFFF4F5F7), context.appColors.panel),
      borderRadius: BorderRadius.circular(11),
    ),
    child: Row(
      children: [
        const SizedBox(width: 13),
        Icon(
          DesignIcons.search,
          size: 18,
          color: context.appTone(
            const Color(0xFFA0A6B0),
            context.appColors.muted,
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: TextField(
            key: fieldKey,
            controller: controller,
            focusNode: focusNode,
            autofocus: autofocus,
            onChanged: onChanged,
            onSubmitted: onSubmitted,
            textAlignVertical: TextAlignVertical.center,
            style: TextStyle(fontSize: 14, color: context.appColors.ink),
            cursorColor: context.appColors.blue,
            decoration: InputDecoration(
              isDense: true,
              filled: false,
              contentPadding: EdgeInsets.zero,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              hintText: hintText,
              hintStyle: TextStyle(
                fontSize: 14,
                color: context.appColors.muted,
              ),
            ),
          ),
        ),
        ?trailing,
        if (trailing == null) const SizedBox(width: 14),
      ],
    ),
  );
}

/// Draft `.switch`: 44×26 capsule with a white knob, no Material splash.
class SwitchDot extends StatelessWidget {
  const SwitchDot({
    super.key,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticLabel,
    toggled: value,
    button: true,
    child: GestureDetector(
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 44,
        height: 26,
        padding: const EdgeInsets.all(3),
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        decoration: BoxDecoration(
          color: value
              ? context.appColors.blue
              : context.appTone(
                  const Color(0xFFD7DAE0),
                  context.appColors.line,
                ),
          borderRadius: BorderRadius.circular(AppRadii.pill),
        ),
        child: Container(
          width: 20,
          height: 20,
          decoration: const BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
          ),
        ),
      ),
    ),
  );
}

/// Muted multi-line hint block used under lists ("只读取你主动选择的文件。").
class InfoNote extends StatelessWidget {
  const InfoNote({
    super.key,
    required this.lines,
    this.icon = DesignIcons.info,
  });

  final List<String> lines;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: context.appTone(const Color(0xFFF7F8FA), context.appColors.panel),
      borderRadius: BorderRadius.circular(AppRadii.card),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: context.appColors.muted),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in lines)
                Text(
                  line,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    color: context.appColors.muted,
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// Draft `.empty-state`: round tinted symbol, headline, two-line body, one
/// primary action and one quiet link.
class EmptyBlock extends StatelessWidget {
  const EmptyBlock({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.primaryLabel,
    this.onPrimary,
    this.secondaryLabel,
    this.onSecondary,
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String description;
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;
  final bool compact;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: compact ? 12 : 28,
      vertical: compact ? 28 : 56,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: compact ? 64 : 76,
          height: compact ? 64 : 76,
          decoration: BoxDecoration(
            color: context.appColors.softBlue,
            shape: BoxShape.circle,
          ),
          child: Icon(
            icon,
            size: compact ? 28 : 34,
            color: context.appColors.blue,
          ),
        ),
        SizedBox(height: compact ? 16 : 22),
        Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: compact ? 17 : 21,
            fontWeight: FontWeight.w600,
            color: context.appColors.ink,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          description,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13.5,
            height: 1.7,
            color: context.appColors.muted,
          ),
        ),
        if (primaryLabel != null) ...[
          SizedBox(height: compact ? 20 : 26),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: onPrimary,
              child: Text(primaryLabel!),
            ),
          ),
        ],
        if (secondaryLabel case final String label) ...[
          const SizedBox(height: 4),
          TextButton(onPressed: onSecondary, child: Text(label)),
        ],
      ],
    ),
  );
}

/// Rounded theme surface used for cards that are more than a list of rows.
class SurfaceCard extends StatelessWidget {
  const SurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.onTap,
    this.radius = AppRadii.card,
  });

  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final content = Container(
      width: double.infinity,
      padding: padding,
      child: child,
    );
    return Material(
      color: context.appColors.surface,
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
  }
}

/// Small filled label ("分类", "仅搜索", "本地 EPUB", "阅读中").
class PillTag extends StatelessWidget {
  const PillTag(
    this.text, {
    super.key,
    this.tone = PillTone.neutral,
    this.icon,
  });

  final String text;
  final PillTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final (background, foreground) = switch (tone) {
      PillTone.neutral => (
        context.appTone(const Color(0xFFF1F2F5), colors.panel),
        colors.muted,
      ),
      PillTone.blue => (colors.softBlue, colors.blue),
      PillTone.green => (colors.softGreen, colors.green),
      PillTone.danger => (
        context.appTone(
          const Color(0xFFFFEFEE),
          colors.danger.withValues(alpha: .12),
        ),
        context.appTone(const Color(0xFFC2413B), colors.danger),
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: foreground),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

enum PillTone { neutral, blue, green, danger }

/// Horizontal set of mutually exclusive options (draft `.segmented`).
class Segmented<T> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.values,
    required this.labelOf,
    required this.selected,
    required this.onChanged,
    this.keyOf,
  });

  final List<T> values;
  final String Function(T value) labelOf;
  final T selected;
  final ValueChanged<T> onChanged;
  final Key Function(T value)? keyOf;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: context.appTone(const Color(0xFFF1F2F5), context.appColors.panel),
      borderRadius: BorderRadius.circular(9),
    ),
    child: Row(
      children: [
        for (final value in values)
          Expanded(
            child: GestureDetector(
              key: keyOf?.call(value),
              onTap: () => onChanged(value),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: const EdgeInsets.symmetric(vertical: 7),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: value == selected
                      ? context.appTone(Colors.white, context.appColors.line)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                  boxShadow: value == selected
                      ? const [
                          BoxShadow(
                            color: Color(0x14000000),
                            blurRadius: 3,
                            offset: Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Text(
                  labelOf(value),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: value == selected
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: value == selected
                        ? context.appColors.ink
                        : context.appColors.muted,
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
