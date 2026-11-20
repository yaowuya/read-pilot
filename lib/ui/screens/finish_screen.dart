import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/reading_statistics.dart';
import '../../application/local_reading_notes.dart';
import '../../services/note_export.dart';
import '../design_icons.dart';
import '../components/common.dart';
import '../components/book_cover.dart';
import '../components/design.dart';
import '../components/reading_assistant_sheet.dart';
import '../theme.dart';
import 'notes_screen.dart';

/// 设计稿「读完一本书」全屏：回顾笔记与助手，再回书架。
class FinishScreen extends StatelessWidget {
  const FinishScreen({
    super.key,
    required this.controller,
    required this.book,
    required this.onShelf,
    required this.onOpenNote,
    this.saveFile,
  });

  final NoteFileSaver? saveFile;

  final AppController controller;
  final Book book;
  final VoidCallback onShelf;
  final ValueChanged<Bookmark> onOpenNote;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _body(context),
  );

  Widget _body(BuildContext context) {
    final entries = localReadingNotes(controller, bookId: book.id);
    final notes = entries.length;
    final current = controller.book(book.id) ?? book;
    final chapter = current.position.chapterIndex;
    final paragraph = current.position.paragraphIndex;
    final anchor = LocalReadingAnchor.capture(current, chapter, paragraph);
    final activities = controller.readingActivities.where(
      (a) => a.bookId == current.id,
    );
    final days = activities
        .map((a) => DateUtils.dateOnly(a.occurredAt.toLocal()))
        .toSet()
        .length;
    final minutes = ReadingStatistics(activities).duration().inMinutes;
    final hours = minutes <= 0
        ? '—'
        : minutes < 6
        ? '<0.1'
        : (minutes / 60).toStringAsFixed(1);
    return Scaffold(
      backgroundColor: context.appColors.surface,
      appBar: AppTopBar(
        onBack: onShelf,
        actions: [
          CircleIconButton(
            key: const Key('finish-export'),
            tooltip: '导出阅读笔记',
            onPressed: () async {
              try {
                final message = await exportNotesText(entries, save: saveFile);
                if (context.mounted) showMessage(context, message);
              } catch (_) {
                if (context.mounted) {
                  showOperationError(context, '未能导出，请检查目标位置并重试。');
                }
              }
            },
            icon: DesignIcons.share,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(25, 35, 25, 40),
        children: [
          Center(
            child: BookCover(
              book: book,
              imageLoader: controller.loadBookCover,
              width: 95,
              height: 139,
            ),
          ),
          const SizedBox(height: 31),
          Text(
            '又读完了，一段旅程',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 10,
              letterSpacing: 2,
              color: context.appTone(
                const Color(0xFF78889E),
                context.appColors.muted,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '合上书\n也把一些东西留在心里',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: 'NotoSerifSC',
              fontSize: 27,
              height: 1.8,
              letterSpacing: 2,
              fontWeight: FontWeight.w500,
              color: context.appColors.ink,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '${book.title} · 阅读完成',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              height: 1.9,
              color: context.appColors.muted,
            ),
          ),
          const SizedBox(height: 28),
          Tooltip(
            message: '时长按本机相邻阅读足迹估算，间隔超过 30 分钟不计；天数按有足迹的日期统计。',
            child: Row(
              children: [
                _stat(context, hours, '小时相伴（估）'),
                _stat(context, '$notes', '条笔记'),
                _stat(context, days == 0 ? '—' : '$days', '天的阅读'),
              ],
            ),
          ),
          const SizedBox(height: 32),
          FilledButton.icon(
            key: const Key('finish-notes'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => NotesScreen(
                  controller: controller,
                  bookId: book.id,
                  onOpen: onOpenNote,
                ),
              ),
            ),
            icon: const Icon(DesignIcons.notebookPen, size: 17),
            label: const Text('回看我的笔记'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('finish-assistant'),
            style: OutlinedButton.styleFrom(
              backgroundColor: context.appTone(
                const Color(0xFFF2F5FA),
                context.appColors.panel,
              ),
              foregroundColor: context.appTone(
                const Color(0xFF54749D),
                context.appColors.blue,
              ),
              side: BorderSide.none,
              minimumSize: const Size.fromHeight(46),
            ),
            onPressed: !controller.settings.assistantEnabled
                ? null
                : () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    showDragHandle: false,
                    barrierColor: const Color(0x3D141B26),
                    backgroundColor: Colors.transparent,
                    constraints: const BoxConstraints(maxWidth: 620),
                    builder: (_) => ReadingAssistantSheet.forAnchor(
                      controller: controller,
                      book: current,
                      chapterIndex: chapter,
                      paragraphIndex: paragraph,
                      recap: true,
                      onOpenReference: anchor == null
                          ? null
                          : () => onOpenNote(
                              Bookmark(
                                id: 'finish-reference',
                                bookId: current.id,
                                chapterIndex: chapter,
                                paragraphIndex: paragraph,
                                chapterId: anchor.chapterId,
                                sourceId: anchor.sourceId,
                                paragraphFingerprint: anchor.fingerprint,
                                quote: anchor.quote,
                                note: '',
                                createdAt: DateTime.now(),
                              ),
                            ),
                    ),
                  ),
            icon: const Icon(DesignIcons.sparkles, size: 17),
            label: Text(
              controller.settings.assistantEnabled ? '和助手聊聊这本书' : '阅读助手已关闭',
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('finish-shelf'),
              onPressed: onShelf,
              child: const Text('回到书架'),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            '读过的字句，会成为你的另一种记忆。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 2,
              color: context.appColors.muted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(BuildContext context, String value, String label) => Expanded(
    child: Column(
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w400,
            color: context.appColors.ink,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(fontSize: 11, color: context.appColors.muted),
        ),
      ],
    ),
  );
}
