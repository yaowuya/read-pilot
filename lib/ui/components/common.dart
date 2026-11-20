import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../design_icons.dart';
import '../theme.dart';

String errorMessage(Object error) =>
    error is FormatException ? error.message : error.toString();

final _blockTagPattern = RegExp(
  r'<\s*(?:br|/?p|/?div|/?li|/?h[1-6])\s*/?>',
  caseSensitive: false,
);
final _anyTagPattern = RegExp(r'<[^>]*>');
final _htmlEntities = <String, String>{
  '&nbsp;': ' ',
  '&amp;': '&',
  '&lt;': '<',
  '&gt;': '>',
  '&quot;': '"',
  '&#39;': "'",
  '&ldquo;': '“',
  '&rdquo;': '”',
  '&hellip;': '…',
  '&mdash;': '—',
};

/// 书源简介常常直接给出 HTML 片段（`<p class="book-desc">…</p>`、`&nbsp;`），
/// 塞进 Text 就会把标签当成正文显示。这里只在显示层剥掉标签并还原常见实体，
/// 数据层仍按书源原样保存：换源比较、备份与导出都不受这层影响。
String bookIntroText(String raw) {
  if (raw.isEmpty) return '';
  var text = raw
      .replaceAll(
        RegExp(r'<(script|style)[^>]*>[\s\S]*?</\1>', caseSensitive: false),
        '',
      )
      .replaceAll(_blockTagPattern, '\n')
      .replaceAll(_anyTagPattern, '');
  for (final entry in _htmlEntities.entries) {
    text = text.replaceAll(entry.key, entry.value);
  }
  return text
      .replaceAll(RegExp(r'[ \t\u3000]+'), ' ')
      .replaceAll(RegExp(r'\n\s*\n+'), '\n')
      .trim();
}

// 每个根 overlay 只保留最新错误；同一路由只注册一次退场清理，不创建定时器。
final _activeErrors = Expando<_OperationError>();
final _errorOwners = Expando<_ErrorOwner>();

class _ErrorOwner {
  _OperationError? active;
}

class _OperationError {
  _OperationError(
    this.overlay,
    this.owner,
    this.visibility,
    CapturedThemes themes,
    String title,
    String message,
  ) {
    entry = OverlayEntry(
      builder: (_) => themes.wrap(_ErrorBanner(title, message, dismiss)),
    );
    overlay.insert(entry);
    visibility.addListener(_onVisibilityChanged);
  }

  final OverlayState overlay;
  final _ErrorOwner? owner;
  final ValueListenable<TickerModeData> visibility;
  late final OverlayEntry entry;

  // Navigator 会暂停被不透明页面盖住的路由；透明底单不会暂停其下方的页面。
  void _onVisibilityChanged() {
    if (!visibility.value.enabled) dismiss();
  }

  void dismiss() {
    if (_activeErrors[overlay] != this) return;
    _activeErrors[overlay] = null;
    owner?.active = null;
    visibility.removeListener(_onVisibilityChanged);
    entry.remove();
    entry.dispose();
  }
}

/// 在实际发起操作的路由上调用；不遮住整张表单，也不抢走键盘焦点。
void showOperationError(
  BuildContext context,
  String message, {
  String title = '操作失败',
}) {
  if (!context.mounted) return;
  final route = ModalRoute.of(context);
  final visibility = TickerMode.getValuesNotifier(context);
  if (route?.isActive == false || !visibility.value.enabled) return;
  final overlay = Overlay.of(context, rootOverlay: true);
  _activeErrors[overlay]?.dismiss();
  _ErrorOwner? owner;
  if (route != null) {
    owner = _errorOwners[route] ??= _watchErrorOwner(route);
  }
  final themes = InheritedTheme.capture(from: context, to: overlay.context);
  final notice = _OperationError(
    overlay,
    owner,
    visibility,
    themes,
    title,
    message,
  );
  _activeErrors[overlay] = notice;
  owner?.active = notice;
}

_ErrorOwner _watchErrorOwner(ModalRoute<dynamic> route) {
  final owner = _ErrorOwner();
  route.popped.then((_) => owner.active?.dismiss());
  return owner;
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner(this.title, this.message, this.onDismiss);
  final String title;
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Positioned.fill(
      child: SafeArea(
        minimum: const EdgeInsets.symmetric(horizontal: 12),
        child: LayoutBuilder(
          builder: (context, bounds) => Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TapRegion(
                onTapOutside: (_) => onDismiss(),
                child: Material(
                  key: const Key('operation-error'),
                  color: colors.errorContainer,
                  elevation: 5,
                  borderRadius: BorderRadius.circular(AppRadii.card),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 540,
                      maxHeight: bounds.maxHeight * .55,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Icon(
                              Icons.error_outline,
                              color: colors.error,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.symmetric(vertical: 9),
                              child: Semantics(
                                liveRegion: true,
                                container: true,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      title,
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(
                                            color: colors.onErrorContainer,
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    Text(
                                      message,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            color: colors.onErrorContainer,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '关闭错误提示',
                            onPressed: onDismiss,
                            color: colors.onErrorContainer,
                            icon: const Icon(DesignIcons.close),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void showMessage(BuildContext context, String message) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay != null) _activeErrors[overlay]?.dismiss();
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// 换源成功后限时提供目录修正；无障碍导航下保留操作，不抢占其他提示。
void showSourceSwitchSuccess(
  BuildContext context,
  String sourceLabel, {
  required VoidCallback onCorrect,
}) {
  final accessible = MediaQuery.accessibleNavigationOf(context);
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text('已切换到 $sourceLabel。'),
      duration: const Duration(seconds: 3),
      // 带 action 的 SnackBar 默认常驻，仅指定 duration 不会触发超时。
      persist: accessible,
      showCloseIcon: accessible,
      action: SnackBarAction(
        label: '从目录修正',
        onPressed: () {
          if (context.mounted) onCorrect();
        },
      ),
    ),
  );
}

/// Confirms a destructive removal, using the active theme’s danger color.
Future<bool> confirmRemoval(
  BuildContext context,
  String title,
  String description,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(description),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              '确认移除',
              style: TextStyle(color: context.appColors.danger),
            ),
          ),
        ],
      ),
    ) ??
    false;

/// A page heading with an optional action and a secondary caption.
class PageHeading extends StatelessWidget {
  const PageHeading({
    super.key,
    required this.title,
    required this.subtitle,
    this.action,
  });
  final String title;
  final String subtitle;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                title,
                style: Theme.of(context).textTheme.headlineLarge,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              style: TextStyle(
                fontSize: 14,
                color: context.appColors.muted,
                height: 1.7,
              ),
            ),
          ],
        ),
      ),
      if (action != null) ...[const SizedBox(width: 12), action!],
    ],
  );
}

/// A rounded, low-emphasis surface in the current application theme.
class QuietPanel extends StatelessWidget {
  const QuietPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(24),
  });
  final Widget child;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: context.appColors.surface,
      borderRadius: BorderRadius.circular(16),
    ),
    child: child,
  );
}

/// An empty-state message, optionally with a recovery action.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.title,
    required this.description,
    this.action,
  });
  final String title;
  final String description;
  final Widget? action;
  @override
  Widget build(BuildContext context) => QuietPanel(
    child: SizedBox(
      width: double.infinity,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Icon(
              DesignIcons.bookOpen,
              size: 36,
              color: context.appColors.muted,
            ),
          ),
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(
            description,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.appColors.muted, height: 1.7),
          ),
          if (action != null) ...[const SizedBox(height: 20), action!],
        ],
      ),
    ),
  );
}
