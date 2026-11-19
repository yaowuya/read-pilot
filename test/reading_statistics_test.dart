import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/domain/reading_activity.dart';
import 'package:read_pilot/domain/reading_statistics.dart';

void main() {
  ReadingActivity at(DateTime when) => ReadingActivity(
    id: when.toString(),
    bookId: 'b',
    bookTitle: '书',
    author: '作者',
    sourceId: null,
    chapterIndex: 0,
    chapterId: '1',
    chapterTitle: '一',
    kind: ReadingActivityKind.chapter,
    occurredAt: when,
  );
  test(
    'a short reading interval crossing Monday midnight is split, long gaps do not inflate the total',
    () {
      final monday = DateTime(2026, 11, 16);
      final sunday = DateTime(2026, 11, 15);
      final stats = ReadingStatistics([
        at(DateTime(2026, 11, 16, 12)),
        at(DateTime(2026, 11, 15, 23, 50)),
        at(DateTime(2026, 11, 16, 0, 10)),
      ]);
      expect(ReadingStatistics.weekOf(monday), monday);
      expect(ReadingStatistics.weekOf(sunday), DateTime(2026, 11, 9));
      expect(stats.duration().inMinutes, 20);
      expect(
        stats
            .duration(
              from: monday,
              until: ReadingStatistics.dayAfter(monday, 7),
            )
            .inMinutes,
        10,
      );
      expect(stats.duration(until: monday).inMinutes, 10);
    },
  );
}
