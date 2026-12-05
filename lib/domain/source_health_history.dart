import 'source_health.dart';

enum SourceHealthTrigger {
  manual('手动'),
  scheduled('定时');

  const SourceHealthTrigger(this.label);

  final String label;
}

typedef SourceHealthBatchProgress = ({
  SourceHealthTrigger trigger,
  int total,
  int completed,
  int failed,
  int skipped,
});

typedef SourceHealthBatchResult = ({
  int passed,
  int failed,
  int skipped,
  bool cancelled,
});

/// A local verdict summary. The debugger's wire data stays in its session.
final class SourceHealthHistoryEntry {
  const SourceHealthHistoryEntry({
    required this.sourceId,
    required this.sourceName,
    required this.completedAt,
    required this.trigger,
    required this.status,
    required this.duration,
    this.failedStage,
    this.retries = 0,
  });

  static const maxEntries = 100;

  final String sourceId;
  final String sourceName;
  final DateTime completedAt;
  final SourceHealthTrigger trigger;
  final SourceHealthStatus status;
  final Duration duration;
  final SourceHealthStage? failedStage;
  final int retries;

  factory SourceHealthHistoryEntry.fromReport(
    SourceHealthReport report, {
    required DateTime completedAt,
    required SourceHealthTrigger trigger,
  }) {
    final failure = report.results
        .where((result) => result.isFailure)
        .firstOrNull;
    final passed = report.results.any(
      (result) => result.status == SourceHealthStatus.passed,
    );
    return SourceHealthHistoryEntry(
      sourceId: report.sourceId,
      sourceName: String.fromCharCodes(report.sourceName.runes.take(120)),
      completedAt: completedAt,
      trigger: trigger,
      status:
          failure?.status ??
          (passed ? SourceHealthStatus.passed : SourceHealthStatus.skipped),
      duration: report.duration,
      failedStage: failure?.stage,
      retries: report.retries,
    );
  }

  factory SourceHealthHistoryEntry.fromJson(Map<String, Object?> json) =>
      SourceHealthHistoryEntry(
        sourceId: json['sourceId'] as String,
        sourceName: json['sourceName'] as String,
        completedAt: DateTime.parse(json['completedAt'] as String),
        trigger: SourceHealthTrigger.values.byName(json['trigger'] as String),
        status: SourceHealthStatus.values.byName(json['status'] as String),
        duration: Duration(milliseconds: json['durationMillis'] as int),
        failedStage: switch (json['failedStage']) {
          final String stage => SourceHealthStage.values.byName(stage),
          _ => null,
        },
        retries: json['retries'] as int? ?? 0,
      );

  Map<String, Object?> toJson() => {
    'sourceId': sourceId,
    'sourceName': sourceName,
    'completedAt': completedAt.toUtc().toIso8601String(),
    'trigger': trigger.name,
    'status': status.name,
    'durationMillis': duration.inMilliseconds,
    if (failedStage != null) 'failedStage': failedStage!.name,
    if (retries > 0) 'retries': retries,
  };
}
