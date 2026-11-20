import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../domain/reading_activity.dart';
import '../../domain/reading_statistics.dart';
import '../design_icons.dart';
import '../components/book_cover.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../theme.dart';

/// 阅读记录：按设计稿顶部是本周/上周的时长、七天柱状图与三项统计，
/// 下面接最近在读和可筛选的阅读足迹时间线。
class ReadingHistoryScreen extends StatefulWidget {
  const ReadingHistoryScreen({
    super.key,
    required this.controller,
    required this.onOpen,
    this.onResume,
  });

  final AppController controller;
  final ValueChanged<ReadingActivity> onOpen;
  final ValueChanged<Book>? onResume;

  @override
  State<ReadingHistoryScreen> createState() => _ReadingHistoryScreenState();
}

class _ReadingHistoryScreenState extends State<ReadingHistoryScreen> {
  ReadingActivityKind? _kind;
  String? _bookId;
  bool _lastWeek = false;

  static const _weekdays = ['一', '二', '三', '四', '五', '六', '日'];

  String _kindLabel(ReadingActivityKind kind) => switch (kind) {
    ReadingActivityKind.opened => '开始阅读',
    ReadingActivityKind.chapter => '阅读章节',
    ReadingActivityKind.finished => '读完本书',
  };

  String _timeLabel(DateTime value) {
    final local = value.toLocal();
    String two(int number) => number.toString().padLeft(2, '0');
    return '${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }

  DateTime get _weekStart => ReadingStatistics.weekOf(DateTime.now());
  DateTime get _rangeStart =>
      ReadingStatistics.dayAfter(_weekStart, _lastWeek ? -7 : 0);
  DateTime get _rangeEnd => ReadingStatistics.dayAfter(_rangeStart, 7);

  List<ReadingActivity> _inRange(List<ReadingActivity> activities) => [
    for (final activity in activities)
      if (!activity.occurredAt.toLocal().isBefore(_rangeStart) &&
          activity.occurredAt.toLocal().isBefore(_rangeEnd))
        activity,
  ];

  List<int> _dailyMinutes(ReadingStatistics stats) => [
    for (var i = 0; i < 7; i++)
      stats
          .duration(
            from: ReadingStatistics.dayAfter(_rangeStart, i),
            until: ReadingStatistics.dayAfter(_rangeStart, i + 1),
          )
          .inMinutes,
  ];

  int _dayCount(List<ReadingActivity> activities) => {
    for (final a in activities)
      '${a.occurredAt.toLocal().year}-${a.occurredAt.toLocal().month}-${a.occurredAt.toLocal().day}',
  }.length;

  int _bookCount(List<ReadingActivity> activities) => {
    for (final a in activities)
      if (a.bookId.isNotEmpty) a.bookId,
  }.length;

  Future<void> _clear(BuildContext context) async {
    if (!await confirmRemoval(
      context,
      '清空阅读足迹？',
      '只删除当前设备的阅读足迹，书籍、进度和笔记仍会保留。',
    )) {
      return;
    }
    if (context.mounted) {
      try {
        await widget.controller.clearReadingActivities();
      } catch (error) {
        if (context.mounted) showOperationError(context, errorMessage(error));
      }
    }
  }

  List<ReadingActivity> _filtered(List<ReadingActivity> activities) => [
    for (final activity in activities)
      if ((_kind == null || activity.kind == _kind) &&
          (_bookId == null || activity.bookId == _bookId))
        activity,
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppTopBar(
      onBack: () => Navigator.of(context).maybePop(),
      title: '阅读记录',
      actions: [
        AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) => CircleIconButton(
            key: const Key('reading-history-clear'),
            tooltip: '清空阅读足迹',
            icon: Icons.delete_sweep_outlined,
            selected: false,
            onPressed: widget.controller.readingActivities.isEmpty
                ? null
                : () => _clear(context),
          ),
        ),
      ],
    ),
    body: AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final activities = widget.controller.readingActivities;
        final stats = ReadingStatistics(activities);
        final books = <String, String>{
          for (final activity in activities)
            if (activity.bookId.isNotEmpty) activity.bookId: activity.bookTitle,
        };
        final filtered = _filtered(activities);
        final inRange = _inRange(activities);
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(25, 0, 25, 28),
              children: [
                _weekSwitch(),
                _statHero(stats.duration(from: _rangeStart, until: _rangeEnd)),
                _barChart(_dailyMinutes(stats)),
                _statsGrid(inRange),
                _goal(),
                _recentSection(),
                const SectionLabel('阅读足迹'),
                if (activities.isNotEmpty) _filterRow(books),
                if (activities.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      '打开或切换章节后，会在当前设备留下阅读足迹。',
                      style: TextStyle(
                        color: context.appColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  )
                else if (filtered.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: EmptyState(
                      title: '没有匹配的阅读足迹',
                      description: '试试切换事件或书籍筛选条件。',
                    ),
                  )
                else
                  for (var index = 0; index < filtered.length; index++)
                    _activityRow(filtered[index], index),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _weekSwitch() => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Container(
        width: 190,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: context.appTone(
            const Color(0xFFF3F5F8),
            context.appColors.panel,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            _weekTab('本周', !_lastWeek, const Key('history-week-this')),
            _weekTab('上周', _lastWeek, const Key('history-week-last')),
          ],
        ),
      ),
    ),
  );

  Widget _weekTab(String label, bool active, Key key) => Expanded(
    child: GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _lastWeek = label == '上周'),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: active ? context.appColors.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11,
            color: active
                ? context.appTone(
                    const Color(0xFF414E61),
                    context.appColors.ink,
                  )
                : context.appTone(
                    const Color(0xFF89919D),
                    context.appColors.muted,
                  ),
          ),
        ),
      ),
    ),
  );

  Widget _statHero(Duration duration) {
    final hours = duration.inMinutes ~/ 60;
    final minutes = duration.inMinutes % 60;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 20, 0, 16),
      child: Column(
        children: [
          Text(
            _lastWeek ? '上周阅读时长' : '本周阅读时长',
            style: TextStyle(
              fontSize: 12,
              height: 1.3,
              color: context.appColors.muted,
            ),
          ),
          const SizedBox(height: 15),
          Text.rich(
            key: const Key('history-stat-duration'),
            TextSpan(
              children: [
                TextSpan(
                  text: '$hours',
                  style: TextStyle(
                    fontSize: 42,
                    height: 1.2,
                    fontWeight: FontWeight.w400,
                    color: context.appColors.ink,
                  ),
                ),
                TextSpan(
                  text: ' 小时 ',
                  style: TextStyle(
                    fontSize: 14,
                    color: context.appColors.muted,
                  ),
                ),
                TextSpan(
                  text: '$minutes',
                  style: TextStyle(
                    fontSize: 42,
                    height: 1.2,
                    fontWeight: FontWeight.w400,
                    color: context.appColors.ink,
                  ),
                ),
                TextSpan(
                  text: ' 分钟 ',
                  style: TextStyle(
                    fontSize: 14,
                    color: context.appColors.muted,
                  ),
                ),
              ],
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 15),
          Text(
            '慢慢读，也在慢慢积累',
            style: TextStyle(
              fontSize: 11,
              color: context.appTone(
                const Color(0xFF768879),
                context.appColors.positive,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _barChart(List<int> values) {
    final peak = values.fold<int>(
      0,
      (best, value) => value > best ? value : best,
    );
    return Container(
      key: const Key('history-chart'),
      height:
          139 +
          (MediaQuery.textScalerOf(context).scale(10) - 10).clamp(0, 80) * 4,
      margin: const EdgeInsets.only(top: 26),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.appColors.line)),
      ),
      alignment: Alignment.bottomCenter,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var index = 0; index < 7; index++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      '${values[index]}',
                      style: TextStyle(
                        fontSize: 9,
                        color: context.appTone(
                          const Color(0xFFA5ADB8),
                          context.appColors.muted,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      key: Key('history-bar-$index'),
                      width: 17,
                      height: peak == 0 ? 1 : 1 + 89 * values[index] / peak,
                      decoration: BoxDecoration(
                        color: !_lastWeek && index == DateTime.now().weekday - 1
                            ? context.appTone(
                                const Color(0xFF6C96D4),
                                context.appColors.blue,
                              )
                            : context.appTone(
                                const Color(0xFFE6EDF8),
                                context.appColors.blue.withValues(alpha: .55),
                              ),
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(3),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _weekdays[index],
                      style: TextStyle(
                        fontSize: 10,
                        color: context.appTone(
                          const Color(0xFFA5ADB8),
                          context.appColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _statsGrid(List<ReadingActivity> inRange) {
    final notes = widget.controller.noteDates
        .where(
          (note) =>
              !note.toLocal().isBefore(_rangeStart) &&
              note.toLocal().isBefore(_rangeEnd),
        )
        .length;
    return Container(
      margin: const EdgeInsets.only(top: 23, bottom: 31),
      child: Row(
        children: [
          _statCell(
            '${_dayCount(inRange)}',
            '天',
            '有书相伴',
            const Key('history-stat-days'),
          ),
          _statCell(
            '${_bookCount(inRange)}',
            '本',
            '阅读书籍',
            const Key('history-stat-books'),
          ),
          _statCell('$notes', '条', '留下笔记', const Key('history-stat-notes')),
        ],
      ),
    );
  }

  Widget _statCell(String value, String unit, String label, Key key) =>
      Expanded(
        child: Column(
          key: key,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: value,
                    style: TextStyle(
                      fontSize: 23,
                      height: 1.2,
                      fontWeight: FontWeight.w400,
                      color: context.appTone(
                        const Color(0xFF3B4656),
                        context.appColors.ink,
                      ),
                    ),
                  ),
                  TextSpan(
                    text: unit,
                    style: TextStyle(
                      fontSize: 10,
                      color: context.appColors.muted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                height: 1.2,
                color: context.appTone(
                  const Color(0xFF929AA5),
                  context.appColors.muted,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _goal() => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: context.appTone(const Color(0xFFF5F8FC), context.appColors.panel),
      borderRadius: BorderRadius.circular(AppRadii.card),
    ),
    child: Row(
      children: [
        Icon(
          DesignIcons.leaf,
          size: 30,
          color: context.appTone(
            const Color(0xFF83A5D4),
            context.appColors.blue,
          ),
        ),
        const SizedBox(width: 15),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '不着急，一页也是进步',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                  color: context.appTone(
                    const Color(0xFF5C7595),
                    context.appColors.blue,
                  ),
                ),
              ),
              SizedBox(height: 7),
              Text(
                '让阅读成为生活里自然的一部分',
                style: TextStyle(
                  fontSize: 10,
                  height: 1.2,
                  color: context.appColors.muted,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _recentSection() {
    final recent =
        [
          for (final book in widget.controller.books)
            if (book.hasStarted) book,
        ]..sort((a, b) {
          final left = a.lastOpenedAt ?? DateTime(1970);
          final right = b.lastOpenedAt ?? DateTime(1970);
          return right.compareTo(left);
        });
    if (recent.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 27),
        Semantics(
          header: true,
          child: const Text(
            '最近在读',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 18),
        for (final book in recent.take(2)) _recentRow(book),
      ],
    );
  }

  Widget _recentRow(Book book) => InkWell(
    onTap: widget.onResume == null ? null : () => widget.onResume!(book),
    child: Padding(
      key: Key('history-recent-book-${book.id}'),
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: BookCover(
              book: book,
              imageLoader: widget.controller.loadBookCover,
              width: 53,
              height: 77,
            ),
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  book.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: context.appColors.muted,
                  ),
                ),
                const SizedBox(height: 6),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.appTone(
                      const Color(0xFFF4F5F7),
                      context.appColors.panel,
                    ),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    child: Text(
                      book.finished ? '已读完' : '阅读中',
                      style: TextStyle(
                        fontSize: 9,
                        color: context.appColors.muted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (widget.onResume != null)
            Icon(
              DesignIcons.chevronRight,
              size: 16,
              color: context.appColors.muted,
            ),
        ],
      ),
    ),
  );

  Widget _filterRow(Map<String, String> books) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilterChip(
          key: const Key('history-kind-all'),
          label: const Text('全部事件'),
          selected: _kind == null,
          onSelected: (_) => setState(() => _kind = null),
        ),
        for (final kind in ReadingActivityKind.values)
          FilterChip(
            key: Key('history-kind-${kind.name}'),
            label: Text(_kindLabel(kind)),
            selected: _kind == kind,
            onSelected: (_) => setState(() => _kind = kind),
          ),
        PopupMenuButton<String>(
          key: const Key('history-book-filter'),
          tooltip: '筛选书籍',
          onSelected: (bookId) =>
              setState(() => _bookId = bookId.isEmpty ? null : bookId),
          itemBuilder: (_) => [
            const PopupMenuItem<String>(value: '', child: Text('全部书籍')),
            for (final entry in books.entries)
              PopupMenuItem<String>(
                key: Key('history-book-option-${entry.key}'),
                value: entry.key,
                child: Text(entry.value),
              ),
          ],
          child: Chip(
            avatar: const Icon(Icons.menu_book_outlined, size: 18),
            label: Text(_bookId == null ? '全部书籍' : books[_bookId] ?? '已移除书籍'),
          ),
        ),
      ],
    ),
  );

  Widget _activityRow(ReadingActivity activity, int index) => InkWell(
    key: Key('reading-history-item-$index'),
    borderRadius: BorderRadius.circular(12),
    onTap: () => widget.onOpen(activity),
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.appColors.line)),
      ),
      child: Row(
        children: [
          Icon(
            switch (activity.kind) {
              ReadingActivityKind.opened => Icons.menu_book_outlined,
              ReadingActivityKind.chapter => Icons.auto_stories_outlined,
              ReadingActivityKind.finished => Icons.emoji_events_outlined,
            },
            color: context.appColors.blue,
            size: 20,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  activity.bookTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${activity.chapterTitle} · ${_kindLabel(activity.kind)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.3,
                    color: context.appColors.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            _timeLabel(activity.occurredAt),
            style: TextStyle(fontSize: 11, color: context.appColors.muted),
          ),
        ],
      ),
    ),
  );
}
