import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/source_check_settings.dart';
import '../../domain/source_health.dart';
import '../../domain/source_health_history.dart';
import '../theme.dart';
import 'common.dart';

class SourceHealthManagementSheet extends StatefulWidget {
  const SourceHealthManagementSheet({super.key, required this.controller});

  final AppController controller;

  @override
  State<SourceHealthManagementSheet> createState() =>
      _SourceHealthManagementSheetState();
}

class _SourceHealthManagementSheetState
    extends State<SourceHealthManagementSheet> {
  bool _saving = false;

  Future<void> _save(SourceCheckSettings settings) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.controller.updateSourceCheckSettings(settings);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _formatDate(DateTime date) {
    final local = date.toLocal();
    final format = MaterialLocalizations.of(context);
    final time = format.formatTimeOfDay(
      TimeOfDay.fromDateTime(local),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return '${format.formatShortDate(local)} $time';
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .78,
      child: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final controller = widget.controller;
          final history = controller.sourceHealthHistory;
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            itemCount: history.length + 1,
            itemBuilder: (context, index) => index == 0
                ? _settingsAndHeading(controller)
                : _historyRow(history[index - 1]),
          );
        },
      ),
    ),
  );

  Widget _settingsAndHeading(AppController controller) {
    final settings = controller.sourceCheckSettings;
    final next = controller.nextSourceCheckAt;
    final progress = controller.sourceHealthBatch;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('校验计划与记录', style: theme.textTheme.titleLarge),
        const SizedBox(height: 16),
        Text('定时校验', style: theme.textTheme.titleMedium),
        Text(
          '应用运行期间，每轮最多校验 ${AppController.maxScheduledSourceChecks} 条已启用的文字书源。',
          style: TextStyle(color: context.appColors.muted),
        ),
        DropdownButton<SourceCheckInterval>(
          key: const Key('source-health-interval'),
          isExpanded: true,
          value: settings.monitorInterval,
          items: [
            for (final interval in SourceCheckInterval.values)
              DropdownMenuItem(value: interval, child: Text(interval.label)),
          ],
          onChanged: _saving
              ? null
              : (interval) {
                  if (interval != null) {
                    _save(settings.copyWith(monitorInterval: interval));
                  }
                },
        ),
        if (next != null) Text('下次计划 ${_formatDate(next)}'),
        SwitchListTile(
          key: const Key('source-health-retry'),
          contentPadding: EdgeInsets.zero,
          title: const Text('网络波动时重试'),
          subtitle: const Text('每条书源的校验最多重试一次。'),
          value: settings.retryTransientRequests,
          onChanged: _saving
              ? null
              : (enabled) =>
                    _save(settings.copyWith(retryTransientRequests: enabled)),
        ),
        if (progress != null)
          Row(
            children: [
              Expanded(
                child: Text(
                  '${progress.trigger.label}校验 ${progress.completed}/${progress.total}'
                  ' · ${progress.failed} 个需处理 · ${progress.skipped} 个跳过',
                ),
              ),
              TextButton(
                onPressed: controller.cancelSourceHealthBatch,
                child: const Text('停止校验'),
              ),
            ],
          ),
        const Divider(height: 30),
        Text('诊断历史', style: theme.textTheme.titleMedium),
        if (controller.sourceHealthHistory.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text('还没有校验记录。'),
          ),
      ],
    );
  }

  Widget _historyRow(SourceHealthHistoryEntry entry) {
    final status = switch (entry.status) {
      SourceHealthStatus.passed => '通过',
      SourceHealthStatus.skipped => '跳过',
      SourceHealthStatus.failed => '失败',
      SourceHealthStatus.timedOut => '超时',
      SourceHealthStatus.cancelled => '已停止',
    };
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        entry.sourceName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        [
          _formatDate(entry.completedAt),
          entry.trigger.label,
          if (entry.failedStage != null) entry.failedStage!.label,
          '${entry.duration.inMilliseconds} ms',
          if (entry.retries > 0) '重试 ${entry.retries} 次',
        ].join(' · '),
      ),
      trailing: Text(status),
    );
  }
}
