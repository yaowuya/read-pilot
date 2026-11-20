import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/reading_statistics.dart';
import '../components/design.dart';
import '../design_icons.dart';
import '../theme.dart';

/// 我的：头像与签名、读书统计、以及按稿分组的功能入口。
///
/// 设计稿把「书源管理」「导入书籍」「备份与同步」「通用设置」都收进这一页，
/// 底部导航因此只需要三项；这里只负责入口与统计，不重复实现各页逻辑。
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({
    super.key,
    required this.controller,
    required this.onNotes,
    required this.onHistory,
    required this.onSources,
    required this.onImport,
    required this.onBackup,
    required this.onSettings,
  });

  final AppController controller;
  final VoidCallback onNotes;
  final VoidCallback onHistory;
  final VoidCallback onSources;
  final VoidCallback onImport;
  final VoidCallback onBackup;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final books = controller.books;
    final finished = books.where((book) => book.finished).length;
    final notes = controller.noteDates.length;
    final stats = ReadingStatistics(controller.readingActivities);
    final start = ReadingStatistics.weekOf(DateTime.now());
    final week = stats.duration(
      from: start,
      until: ReadingStatistics.dayAfter(start, 7),
    );
    final duration = stats.duration();
    final hours = duration.inMinutes ~/ 60;
    final minutes = duration.inMinutes % 60;
    final enabledSources = controller.sources
        .where((source) => source.enabled)
        .length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 650;
        return ListView(
          padding: EdgeInsets.fromLTRB(
            compact ? AppSpacing.page : AppSpacing.pageWide,
            29,
            compact ? AppSpacing.page : AppSpacing.pageWide,
            32,
          ),
          children: [
            _header(context),
            const SizedBox(height: 25),
            InkWell(
              key: const Key('profile-stats'),
              onTap: onHistory,
              borderRadius: BorderRadius.circular(AppRadii.card),
              child: _statsCard(
                context,
                hours: hours,
                minutes: minutes,
                finished: finished,
                notes: notes,
              ),
            ),
            const SizedBox(height: 26),
            RowCard(
              children: [
                ListRow(
                  icon: DesignIcons.notebookPen,
                  title: '读书笔记',
                  onTap: onNotes,
                ),
                ListRow(
                  icon: DesignIcons.chart,
                  title: '阅读记录',
                  trailingText:
                      '本周 ${week.inHours > 0 ? '${week.inHours} 小时 ${week.inMinutes % 60} 分钟' : '${week.inMinutes} 分钟'}',
                  onTap: onHistory,
                ),
              ],
            ),
            const SectionLabel('内容与数据'),
            RowCard(
              children: [
                ListRow(
                  icon: DesignIcons.fileUp,
                  title: '导入书籍',
                  trailingText: 'TXT · EPUB',
                  onTap: onImport,
                ),
                ListRow(
                  icon: DesignIcons.layers,
                  title: '书源管理',
                  trailingText: '$enabledSources 个已启用',
                  onTap: onSources,
                ),
                ListRow(
                  icon: DesignIcons.cloud,
                  title: '备份与同步',
                  trailingText: '本机保存',
                  onTap: onBackup,
                ),
              ],
            ),
            const SectionLabel('偏好'),
            RowCard(
              children: [
                ListRow(
                  icon: DesignIcons.settings,
                  title: '通用设置',
                  onTap: onSettings,
                ),
              ],
            ),
            const SizedBox(height: 30),
            Center(
              child: Text(
                '读得慢一点，也没有关系。',
                style: TextStyle(
                  fontSize: 13,
                  fontFamily: 'NotoSerifSC',
                  height: 2.2,
                  color: context.appColors.muted,
                ),
              ),
            ),
            const SizedBox(height: 20),
          ],
        );
      },
    );
  }

  Widget _header(BuildContext context) => Row(
    children: [
      ExcludeSemantics(
        child: CircleAvatar(
          radius: 28.5,
          backgroundColor: context.appTone(
            const Color(0xFFEDF4FB),
            context.appColors.softBlue,
          ),
          child: Text(
            '阅',
            style: TextStyle(
              fontFamily: 'NotoSerifSC',
              fontSize: 23,
              height: 1.2,
              fontWeight: FontWeight.w400,
              color: context.appTone(
                const Color(0xFF7E9ABB),
                context.appColors.blue,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(width: 16),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '阅读者',
              style: TextStyle(
                fontSize: 22,
                height: 1.2,
                fontWeight: FontWeight.w500,
              ),
            ),
            SizedBox(height: 8),
            Text(
              '给生活留一页空白',
              style: TextStyle(
                fontSize: 11,
                height: 1.2,
                color: context.appColors.muted,
              ),
            ),
          ],
        ),
      ),
      IconButton(
        key: const Key('profile-settings'),
        tooltip: '设置',
        onPressed: onSettings,
        icon: const Icon(DesignIcons.settings, size: 21),
        color: context.appColors.muted,
      ),
    ],
  );

  Widget _statsCard(
    BuildContext context, {
    required int hours,
    required int minutes,
    required int finished,
    required int notes,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 23),
    decoration: BoxDecoration(
      color: context.appColors.panel,
      borderRadius: BorderRadius.circular(AppRadii.card),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '与书相伴的日子',
                style: TextStyle(
                  fontSize: 10,
                  height: 1.2,
                  letterSpacing: 1,
                  color: context.appTone(
                    const Color(0xFF929BA7),
                    context.appColors.muted,
                  ),
                ),
              ),
            ),
            Icon(
              DesignIcons.chevronRight,
              size: 18,
              color: context.appTone(
                const Color(0xFFB0B7C1),
                context.appColors.muted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            _durationStat(context, hours, minutes),
            _stat(context, '$finished', '本', '读完的书'),
            _stat(context, '$notes', '条', '读书笔记'),
          ],
        ),
      ],
    ),
  );

  Widget _durationStat(BuildContext context, int hours, int minutes) =>
      Expanded(
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  '$hours',
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w400,
                    height: 1.2,
                    color: context.appTone(
                      const Color(0xFF3B4656),
                      context.appColors.ink,
                    ),
                  ),
                ),
                Text(
                  '时',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    color: context.appTone(
                      const Color(0xFF9FA7B2),
                      context.appColors.muted,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Text(
                  '$minutes',
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w400,
                    height: 1.2,
                    color: context.appTone(
                      const Color(0xFF3B4656),
                      context.appColors.ink,
                    ),
                  ),
                ),
                Text(
                  '分',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    color: context.appTone(
                      const Color(0xFF9FA7B2),
                      context.appColors.muted,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '累计阅读',
              style: TextStyle(
                fontSize: 10,
                height: 1.2,
                color: context.appTone(
                  const Color(0xFF9DA5B1),
                  context.appColors.muted,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _stat(BuildContext context, String value, String unit, String label) =>
      Expanded(
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w400,
                    height: 1.2,
                    color: context.appTone(
                      const Color(0xFF3B4656),
                      context.appColors.ink,
                    ),
                  ),
                ),
                const SizedBox(width: 3),
                Text(
                  unit,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    color: context.appTone(
                      const Color(0xFF9FA7B2),
                      context.appColors.muted,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                height: 1.2,
                color: context.appTone(
                  const Color(0xFF9DA5B1),
                  context.appColors.muted,
                ),
              ),
            ),
          ],
        ),
      );
}
