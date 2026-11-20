import 'package:flutter/material.dart';
import '../../application/local_reading_notes.dart';
import '../../services/note_export.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../components/book_cover.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../design_icons.dart';
import '../theme.dart';

/// 设计稿 `.note-card` 一组中性色，主题色板没有收录。
const _headInk = Color(0xFF8B96A7);
const _dateInk = Color(0xFFB1B8C1);
const _quoteLine = Color(0xFFD8C083);
const _quoteInk = Color(0xFF73767E);
const _countInk = Color(0xFFA6AEB9);
const _noteInk = Color(0xFFA1A7B1);
const _bottomInk = Color(0xFFB0B7C1);
const _actionInk = Color(0xFF9EA9BA);

/// 读书笔记：按设计稿把书签与想法排成一路发丝线分隔的引文卡。
///
/// 搜索只过滤本机已有的笔记（书名、划线、想法三处任一命中），不发网络请求；
/// 从阅读器进入时带 [bookId]，仅看这一本书。导出当前列表为 UTF-8 纯文本文件。
class NotesScreen extends StatefulWidget {
  const NotesScreen({
    super.key,
    required this.controller,
    required this.onOpen,
    this.bookId,
    this.saveFile,
  });

  final NoteFileSaver? saveFile;

  final AppController controller;
  final String? bookId;
  final ValueChanged<Bookmark> onOpen;

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  final _query = TextEditingController();
  String _keyword = '';

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<LocalNoteEntry> get _notes => localReadingNotes(
    widget.controller,
    bookId: widget.bookId,
  ).where((entry) => entry.matches(_keyword)).toList();

  /// 设计稿用「今天 10:24 / 昨天 21:16」，更早的只留日期。
  String _dateLabel(DateTime value) {
    final local = value.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(local.year, local.month, local.day);
    String two(int number) => number.toString().padLeft(2, '0');
    if (day == today) return '今天 ${two(local.hour)}:${two(local.minute)}';
    if (day == today.subtract(const Duration(days: 1))) {
      return '昨天 ${two(local.hour)}:${two(local.minute)}';
    }
    if (local.year == now.year) return '${local.month}月${local.day}日';
    return '${local.year}年${local.month}月${local.day}日';
  }

  Future<void> _delete(LocalNoteEntry entry) async {
    if (!await confirmRemoval(context, '删除这条笔记？', '这条划线与想法将从本机移除，不影响书籍正文。')) {
      return;
    }
    if (!mounted) return;
    try {
      await entry.delete(widget.controller);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.appColors.surface,
    appBar: AppTopBar(
      onBack: () => Navigator.of(context).maybePop(),
      title: '读书笔记',
      actions: [
        CircleIconButton(
          key: const Key('notes-export'),
          icon: DesignIcons.share,
          tooltip: '导出笔记',
          onPressed: () async {
            try {
              final message = await exportNotesText(
                _notes,
                save: widget.saveFile,
              );
              if (context.mounted) showMessage(context, message);
            } catch (_) {
              if (context.mounted) {
                showOperationError(context, '导出失败，请检查目标位置并重试。');
              }
            }
          },
        ),
      ],
    ),
    body: AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final notes = _notes;
        return ListView(
          padding: const EdgeInsets.fromLTRB(25, 14, 25, 28),
          children: [
            SearchPill(
              controller: _query,
              fieldKey: const Key('notes-search-field'),
              hintText: '搜索书名、划线或想法',
              onChanged: (value) => setState(() => _keyword = value),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 6),
              child: Text(
                '${notes.length} 条笔记 · 只属于你的阅读痕迹',
                key: const Key('notes-count'),
                style: TextStyle(
                  fontSize: 11,
                  color: context.appTone(_countInk, context.appColors.muted),
                ),
              ),
            ),
            if (notes.isEmpty)
              EmptyBlock(
                icon: DesignIcons.notebookPen,
                title: _keyword.trim().isEmpty ? '写下第一条想法' : '没有找到相关笔记',
                description: _keyword.trim().isEmpty
                    ? '阅读时，选中一句话\n就可以开始记录'
                    : '试试其他书名、章节或摘录中的字词。',
              )
            else
              for (final note in notes) _noteCard(note),
          ],
        );
      },
    ),
  );

  Widget _noteCard(LocalNoteEntry entry) {
    final note = entry.note;
    final book = widget.controller.book(note.bookId);
    return Container(
      key: Key('note-card-${note.id}'),
      padding: const EdgeInsets.fromLTRB(0, 22, 0, 19),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.appColors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _noteCover(book),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  book?.title ?? '已移除的书籍',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: context.appTone(_headInk, context.appColors.muted),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _dateLabel(note.createdAt),
                style: TextStyle(
                  fontSize: 9,
                  color: context.appTone(_dateInk, context.appColors.muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: context.appTone(_quoteLine, context.appColors.warning),
                  width: 2,
                ),
              ),
            ),
            padding: const EdgeInsets.only(left: 12),
            child: Text(
              note.quote,
              style: TextStyle(
                fontSize: 14,
                height: 1.9,
                color: context.appTone(_quoteInk, context.appColors.ink),
              ),
            ),
          ),
          if (note.note.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              note.note,
              style: TextStyle(
                fontSize: 12,
                height: 1.9,
                color: context.appTone(_noteInk, context.appColors.muted),
              ),
            ),
          ],
          const SizedBox(height: 11),
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: InkWell(
                    key: Key('note-jump-${note.id}'),
                    onTap: entry.canLocate ? () => widget.onOpen(note) : null,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              entry.chapterTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                color: book == null
                                    ? context.appTone(
                                        _bottomInk,
                                        context.appColors.muted,
                                      )
                                    : context.appTone(
                                        _actionInk,
                                        context.appColors.muted,
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            DesignIcons.arrowUpRight,
                            size: 15,
                            color: book == null
                                ? context.appTone(
                                    _bottomInk,
                                    context.appColors.muted,
                                  )
                                : context.appTone(
                                    _actionInk,
                                    context.appColors.muted,
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: Key('note-delete-${note.id}'),
                tooltip: '删除这条笔记',
                onPressed: () => _delete(entry),
                iconSize: 15,
                color: context.appTone(_actionInk, context.appColors.muted),
                padding: const EdgeInsets.all(5),
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                visualDensity: VisualDensity.compact,
                icon: const Icon(DesignIcons.trash),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _noteCover(Book? book) {
    if (book == null) {
      return Container(
        width: 21,
        height: 29,
        decoration: BoxDecoration(
          color: context.appColors.softBlue,
          borderRadius: BorderRadius.circular(2),
        ),
      );
    }
    // 设计稿封面上限 21×29，[BookCover] 的回落排版到不了这么小，先按 2 倍
    // 画出来再整体缩到目标尺寸，省得它内部的文字列溢出。
    return SizedBox(
      width: 21,
      height: 29,
      child: FittedBox(
        fit: BoxFit.fill,
        child: SizedBox(
          width: 42,
          height: 58,
          child: BookCover(
            book: book,
            imageLoader: widget.controller.loadBookCover,
            width: 42,
            height: 58,
          ),
        ),
      ),
    );
  }
}
