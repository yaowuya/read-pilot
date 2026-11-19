import 'reading_activity.dart';

/// An estimate from the bounded local activity log, not a reading-time timer.
/// Clipping intervals instead of counting events keeps midnight and week totals consistent.
class ReadingStatistics {
  ReadingStatistics(Iterable<ReadingActivity> activities)
    : _times = [for (final a in activities) a.occurredAt.toLocal()]..sort();
  final List<DateTime> _times;
  static const _sessionCap = Duration(minutes: 30);

  static DateTime weekOf(DateTime date) {
    final local = date.toLocal();
    return DateTime(local.year, local.month, local.day - local.weekday + 1);
  }

  static DateTime dayAfter(DateTime day, int offset) =>
      DateTime(day.year, day.month, day.day + offset);

  Duration duration({DateTime? from, DateTime? until}) {
    var total = Duration.zero;
    for (var i = 1; i < _times.length; i++) {
      var start = _times[i - 1];
      var end = _times[i];
      if (end.difference(start) > _sessionCap) continue;
      if (from != null && start.isBefore(from)) start = from;
      if (until != null && end.isAfter(until)) end = until;
      if (end.isAfter(start)) total += end.difference(start);
    }
    return total;
  }
}
