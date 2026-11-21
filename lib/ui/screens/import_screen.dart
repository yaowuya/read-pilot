import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../components/book_cover.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../design_icons.dart';
import '../theme.dart';

/// Import only explicitly selected files or one confirmed, bundled sample.
class ImportScreen extends StatefulWidget {
  const ImportScreen({
    super.key,
    required this.controller,
    required this.onPickFiles,
    required this.onSampleAdded,
    required this.onSources,
  });
  final AppController controller;
  final Future<bool> Function() onPickFiles;
  final VoidCallback onSampleAdded;
  final VoidCallback onSources;
  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  bool _busy = false;

  Future<void> _perform(Future<bool> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final done = await action();
      if (done && mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (mounted) {
        showOperationError(context, errorMessage(error), title: '导入书籍失败');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _sample() async {
    final catalog = await widget.controller.loadCatalog();
    if (!mounted) return false;
    final book = catalog
        .where(
          (b) =>
              b.sourceId == null &&
              b.chapters.isNotEmpty &&
              b.chapters.first.isCached,
        )
        .firstOrNull;
    if (book == null) throw const FormatException('本机没有可试读的示例书籍。');
    final exists = widget.controller.book(book.id) != null;
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(25, 0, 25, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '导入预览',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(sheet),
                    icon: const Icon(DesignIcons.close),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  BookCover(book: book, width: 45, height: 65),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(book.title, style: const TextStyle(fontSize: 16)),
                        Text(
                          '${book.author} · 本地试读',
                          style: TextStyle(
                            fontSize: 11,
                            color: sheet.appColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              InfoNote(
                lines: [
                  exists ? '这本书已在你的书架。' : '将添加 1 本书到书架。',
                  '示例正文随应用提供，无需下载。',
                ],
              ),
              const SizedBox(height: 22),
              FilledButton(
                key: const Key('import-confirm-sample'),
                onPressed: () => Navigator.pop(sheet, true),
                child: Text(exists ? '返回书架' : '确认添加到书架'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || confirmed != true) return false;
    await widget.controller.addBook(book);
    if (!mounted) return false;
    widget.onSampleAdded();
    return true;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppTopBar(
      onBack: () => Navigator.of(context).maybePop(),
      title: '导入书籍',
    ),
    body: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(25, 40, 25, 28),
          children: [
            Center(
              child: Container(
                width: 82,
                height: 82,
                decoration: BoxDecoration(
                  color: context.appTone(
                    const Color(0xFFF0F5FD),
                    context.appColors.softBlue,
                  ),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(
                  DesignIcons.bookUp,
                  size: 35,
                  color: context.appTone(
                    const Color(0xFF7D9ECB),
                    context.appColors.blue,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 23),
            const Center(
              child: Text(
                '把你的书，带进来',
                style: TextStyle(
                  fontSize: 22,
                  height: 1.25,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '喜欢的书籍，熟悉的阅读方式\n从一份文件开始就好',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: context.appColors.muted,
                height: 1.9,
              ),
            ),
            const SizedBox(height: 24),
            _OptionTile(
              key: const Key('import-pick-files'),
              icon: DesignIcons.folderOpen,
              title: '从本机选择文件',
              description: '支持 TXT / EPUB 格式，可多选',
              onTap: _busy ? null : () => _perform(widget.onPickFiles),
            ),
            _OptionTile(
              key: const Key('import-sample'),
              icon: DesignIcons.bookOpen,
              title: '先试读一本',
              description: '用示例书籍体验导入与阅读',
              onTap: _busy ? null : () => _perform(_sample),
            ),
            _OptionTile(
              key: const Key('import-sources'),
              icon: DesignIcons.globe,
              title: '添加在线书源',
              description: '已有书源？导入后即可搜索',
              onTap: _busy ? null : widget.onSources,
            ),
            const SizedBox(height: 23),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 17, horizontal: 15),
              decoration: BoxDecoration(
                color: context.appTone(
                  const Color(0xFFF7F9FC),
                  context.appColors.panel,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '只读取你主动选择的文件。\n书籍保存在本机，随时可以备份。',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.9,
                  color: context.appColors.muted,
                ),
              ),
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                Icon(
                  DesignIcons.info,
                  size: 14,
                  color: context.appColors.muted,
                ),
                SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'TXT 和 EPUB 都在本机解析，无需上传文件。',
                    style: TextStyle(
                      fontSize: 10,
                      color: context.appColors.muted,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String description;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 13),
    child: Material(
      color: context.appColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: context.appTone(
            const Color(0xFFE9EDF3),
            context.appColors.line,
          ),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(17),
          child: Row(
            children: [
              Icon(
                icon,
                size: 23,
                color: context.appTone(
                  const Color(0xFF7C93B2),
                  context.appColors.blue,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.3,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      description,
                      style: TextStyle(
                        fontSize: 10,
                        height: 1.5,
                        color: context.appColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                DesignIcons.chevronRight,
                color: context.appTone(
                  const Color(0xFFB0B8C3),
                  context.appColors.muted,
                ),
                size: 16,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
