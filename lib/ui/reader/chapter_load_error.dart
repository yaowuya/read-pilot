import 'package:flutter/material.dart';

import '../../services/source_engine.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../design_icons.dart';
import '../theme.dart';
import '../../domain/reader_settings.dart';
import 'reader_sheet_route.dart';

/// Recovery is selected by typed transport evidence, never words in source HTML.
class ChapterLoadError extends StatelessWidget {
  const ChapterLoadError({
    super.key,
    this.preference = ReaderTheme.paper,
    required this.error,
    required this.ink,
    required this.muted,
    required this.sourceLabel,
    required this.chapterTitle,
    required this.cached,
    required this.total,
    required this.onRetry,
    this.onReadCache,
    this.onChangeSource,
    this.onReturn,
  });

  final ReaderTheme preference;
  final Object error;
  final Color ink, muted;
  final String sourceLabel, chapterTitle;
  final int cached, total;
  final VoidCallback onRetry;
  final VoidCallback? onReadCache, onChangeSource, onReturn;

  void _showLoginGuide(BuildContext context) {
    showReaderSheet<void>(
      context: context,
      preference: preference,
      paper: false,
      isScrollControlled: false,
      constraints: null,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('来源登录', style: Theme.of(sheet).textTheme.titleLarge),
              const SizedBox(height: 12),
              Text(
                '「$sourceLabel」要求身份验证。请自行在可信的来源网站确认账号与访问权限；浏览器登录状态不会同步到本应用。',
              ),
              const SizedBox(height: 12),
              const Text('应用不会读取或保存登录凭据，也不会代替你获取访问权限。已有书源配置恢复访问后可重新加载，或更换来源。'),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: () => Navigator.pop(sheet),
                child: const Text('知道了'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final failure = error;
    final kind = failure is SourceException
        ? failure.kind
        : SourceFailureKind.other;
    final offline = kind == SourceFailureKind.offline;
    final login = kind == SourceFailureKind.loginRequired;
    final title = login
        ? '这个来源需要登录'
        : offline
        ? '这一章还没有下载'
        : '这一章，暂时没有加载出来';
    final note = switch (kind) {
      SourceFailureKind.loginRequired => '请先确认你在来源网站的访问权限。',
      SourceFailureKind.offline =>
        cached == 0 ? '当前网络无法到达书源，本书暂无已下载章节。' : '当前网络无法到达书源，可以先阅读已下载内容。',
      SourceFailureKind.timeout => '来源响应超时，阅读进度已为你保留。',
      SourceFailureKind.other || SourceFailureKind.unreadable => '阅读进度已为你保留。',
    };
    final cachePrimary = offline && onReadCache != null;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final standalone = onReturn != null;
    // Screen 26 uses the draft's empty-state metrics. Keep the inline recovery
    // panel compact when a chapter turn fails and the old text is still visible.
    final body = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: standalone ? 25 : 24,
        vertical: 20,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 92,
            height: 92,
            decoration: BoxDecoration(
              color: dark ? muted.withValues(alpha: .09) : AppColors.panel,
              shape: BoxShape.circle,
            ),
            child: Icon(
              login
                  ? DesignIcons.lock
                  : offline
                  ? DesignIcons.wifiOff
                  : DesignIcons.cloudOff,
              size: 37,
              color: dark ? muted : const Color(0xFF81A0C7),
            ),
          ),
          SizedBox(height: standalone ? 26 : 18),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 21,
              height: standalone ? 1.5 : null,
              fontWeight: standalone ? FontWeight.w500 : FontWeight.w600,
              color: ink,
            ),
          ),
          SizedBox(height: standalone ? 14 : 10),
          Text(
            note,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: muted,
              fontSize: standalone ? 12 : null,
              height: standalone ? 2 : 1.6,
            ),
          ),
          SizedBox(height: standalone ? 28 : 20),
          SizedBox(
            width: 205,
            child: FilledButton(
              style: standalone
                  ? FilledButton.styleFrom(
                      minimumSize: const Size(44, 48),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      textStyle: const TextStyle(
                        fontFamily: 'NotoSansSC',
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    )
                  : null,
              key: Key(
                login
                    ? 'reader-error-login'
                    : cachePrimary
                    ? 'reader-error-cache'
                    : 'reader-error-retry',
              ),
              onPressed: login
                  ? () => _showLoginGuide(context)
                  : cachePrimary
                  ? onReadCache
                  : onRetry,
              child: Text(
                login
                    ? '查看登录引导'
                    : cachePrimary
                    ? '阅读已下载章节'
                    : '重新加载',
              ),
            ),
          ),
          if (standalone &&
              (login || onReadCache != null || onChangeSource != null))
            const SizedBox(height: 10),
          if (login || cachePrimary)
            TextButton(
              key: const Key('reader-error-retry'),
              onPressed: onRetry,
              child: const Text('重新加载'),
            ),
          if (kind == SourceFailureKind.timeout && onReadCache != null)
            TextButton(
              key: const Key('reader-error-cache'),
              onPressed: onReadCache,
              child: const Text('阅读已下载章节'),
            ),
          if (onChangeSource != null)
            TextButton(
              key: const Key('reader-error-change-source'),
              onPressed: onChangeSource,
              child: const Text('换个来源试试'),
            ),
          SizedBox(height: standalone ? 16 : 10),
          Container(
            width: double.infinity,
            padding: EdgeInsets.all(standalone ? 15 : 14),
            decoration: BoxDecoration(
              color: dark
                  ? muted.withValues(alpha: .07)
                  : const Color(0xFFF6F8FB),
              borderRadius: BorderRadius.circular(standalone ? 8 : 12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前来源：$sourceLabel\n章节：$chapterTitle',
                  style: TextStyle(color: muted, height: 1.55),
                ),
                Text(
                  errorMessage(error),
                  style: TextStyle(color: muted, height: 1.55),
                ),
                if (offline)
                  Text(
                    '已下载 $cached / $total 章 · 联网后可重试',
                    style: TextStyle(color: muted),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (onReturn == null) return body;

    final surface = dark ? AppColors.night : Colors.white;
    return Theme(
      data: theme.copyWith(
        appBarTheme: theme.appBarTheme.copyWith(
          centerTitle: true,
          backgroundColor: surface,
          foregroundColor: ink,
          surfaceTintColor: Colors.transparent,
          titleTextStyle:
              (theme.appBarTheme.titleTextStyle ??
                      const TextStyle(fontSize: 16))
                  .copyWith(color: ink),
        ),
      ),
      child: Scaffold(
        key: const Key('reader-failure-page'),
        backgroundColor: surface,
        appBar: AppTopBar(title: '返回阅读', onBack: onReturn),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(
                  top: 45,
                ), // 65 including body padding.
                child: body,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
