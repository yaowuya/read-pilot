import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/reader_settings.dart';
import '../components/book_text_rule_sheet.dart';
import '../components/brand_mark.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../components/reader_cache_cleanup_sheet.dart';
import '../components/reader_cache_sheet.dart';
import '../components/reader_preferences.dart';
import '../design_icons.dart';
import '../theme.dart';

const _buildName = String.fromEnvironment('FLUTTER_BUILD_NAME');

/// Local preferences and navigation to reading layout, sources and backups.
class AppSettingsScreen extends StatefulWidget {
  const AppSettingsScreen({
    super.key,
    required this.controller,
    required this.onSources,
    required this.onBackup,
  });
  final AppController controller;
  final VoidCallback onSources;
  final VoidCallback onBackup;
  @override
  State<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends State<AppSettingsScreen> {
  bool _saving = false;
  AppController get controller => widget.controller;

  Future<void> _save(ReaderSettings value, {String? message}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await controller.updateSettings(value);
      if (mounted && message != null) showMessage(context, message);
    } catch (_) {
      if (mounted) showOperationError(context, '未能保存本机设置，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  ListRow _toggle(
    String key,
    IconData icon,
    String label,
    String description,
    bool value,
    ValueChanged<bool> change,
  ) => ListRow(
    icon: icon,
    title: label,
    subtitle: description,
    trailing: SwitchDot(
      key: Key(key),
      semanticLabel: label,
      value: value,
      onChanged: _saving ? null : change,
    ),
  );

  Future<void> _globalTextRules() async {
    try {
      await controller.ensureLibraryRest();
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        constraints: const BoxConstraints(maxWidth: 600),
        builder: (_) => BookTextRuleSheet.global(controller: controller),
      );
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppTopBar(
      onBack: () => Navigator.of(context).maybePop(),
      title: '设置',
    ),
    body: AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final settings = controller.settings;
        final enabled = controller.sources
            .where((source) => source.enabled)
            .length;
        final cached = controller.books
            .where((b) => b.isRemote)
            .fold(0, (sum, b) => sum + b.cachedChapters);
        return ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            0,
            AppSpacing.page,
            28,
          ),
          children: [
            const SectionLabel('阅读'),
            RowCard(
              children: [
                ListRow(
                  icon: DesignIcons.type,
                  title: '阅读排版',
                  trailingText: '字体 · 主题',
                  onTap: () => showReaderPreferences(
                    context,
                    controller,
                    controller.updateSettings,
                  ),
                ),
                _toggle(
                  'settings-clean-text',
                  DesignIcons.eraser,
                  '正文净化',
                  '应用章名和正文的替换规则',
                  settings.cleanText,
                  (v) => _save(settings.copyWith(cleanText: v)),
                ),
                ListRow(
                  key: const Key('settings-global-text-rules'),
                  icon: DesignIcons.eraser,
                  title: '全局替换规则',
                  trailingText: '${controller.globalTextRules.length} 条',
                  onTap: _globalTextRules,
                ),
                _toggle(
                  'settings-assistant',
                  DesignIcons.sparkles,
                  '阅读助手',
                  '在需要时解释与回顾',
                  settings.assistantEnabled,
                  (v) => _save(settings.copyWith(assistantEnabled: v)),
                ),
              ],
            ),
            const SectionLabel('内容与下载'),
            RowCard(
              children: [
                ListRow(
                  key: const Key('settings-sources'),
                  icon: DesignIcons.layers,
                  title: '书源管理',
                  trailingText: '$enabled 个已启用',
                  onTap: widget.onSources,
                ),
                _toggle(
                  'settings-wifi-only',
                  DesignIcons.wifi,
                  '仅在 Wi-Fi 下下载',
                  '限制预读与批量缓存，不影响主动翻阅',
                  settings.wifiOnlyDownloads,
                  (v) => _save(
                    settings.copyWith(wifiOnlyDownloads: v),
                    message: v ? '未确认 Wi-Fi 时，预读与批量缓存将暂停。' : null,
                  ),
                ),
                ListRow(
                  key: const Key('settings-offline'),
                  icon: DesignIcons.hardDrive,
                  title: '离线内容',
                  trailingText: '$cached 章已缓存',
                  onTap: _offline,
                ),
              ],
            ),
            const SectionLabel('数据与应用'),
            RowCard(
              children: [
                ListRow(
                  key: const Key('settings-backup'),
                  icon: DesignIcons.cloud,
                  title: '备份与同步',
                  onTap: widget.onBackup,
                ),
                ListRow(
                  icon: DesignIcons.info,
                  title: '关于阅读',
                  trailingText: _buildName,
                  onTap: _about,
                ),
                ListRow(
                  icon: DesignIcons.rotateCcw,
                  title: '重置阅读排版',
                  onTap: _saving ? null : _reset,
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 32, 0, 12),
              child: Center(
                child: Text(
                  '简单一点，读得久一点。',
                  style: TextStyle(
                    fontFamily: 'serif',
                    color: context.appColors.muted,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  Future<void> _reset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重置阅读排版？'),
        content: const Text('只恢复默认字体、亮度、间距、主题和翻页方式。保留书架、进度、笔记、书源、预设与其他偏好。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复默认排版'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final current = controller.settings;
    await _save(
      const ReaderSettings().copyWith(
        tocDescending: current.tocDescending,
        cleanText: current.cleanText,
        assistantEnabled: current.assistantEnabled,
        wifiOnlyDownloads: current.wifiOnlyDownloads,
      ),
      message: '已恢复默认阅读排版。',
    );
  }

  void _about() => showAboutDialog(
    context: context,
    applicationName: '阅读',
    applicationIcon: const BrandMark(size: 42),
    applicationVersion: _buildName,
    children: const [Text('只在需要时出现的阅读助手。书架、笔记和阅读偏好保存在本机。')],
  );

  void _offline() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * .72,
        ),
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) {
            final remote = controller.books.where((b) => b.isRemote);
            return ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 28),
              children: [
                const Text(
                  '离线内容',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                Text(
                  remote.isEmpty
                      ? '暂无书源书籍可缓存。导入的本地书籍无需下载。'
                      : '仅统计书源书籍的缓存；本地书籍无需下载。',
                  style: TextStyle(
                    fontSize: 12,
                    color: context.appColors.muted,
                  ),
                ),
                for (final book in remote)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(book.title),
                    subtitle: Text(
                      '缓存 ${book.cachedChapters} / ${book.chapters.length} 章',
                    ),
                    trailing: Wrap(
                      children: [
                        IconButton(
                          tooltip: '缓存章节',
                          icon: const Icon(DesignIcons.download),
                          onPressed: book.chapters.isEmpty
                              ? null
                              : () => _manageBook(context, book, false),
                        ),
                        IconButton(
                          tooltip: '清理缓存',
                          icon: const Icon(DesignIcons.eraser),
                          onPressed: book.cachedChapters == 0
                              ? null
                              : () => _manageBook(context, book, true),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );

  void _manageBook(BuildContext context, Book book, bool clear) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => clear
            ? ReaderCacheCleanupSheet(controller: controller, book: book)
            : ReaderCacheSheet(controller: controller, book: book),
      );
}
