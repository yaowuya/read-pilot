import 'book.dart';

enum BatchSourceChangeStatus { matched, notFound, skipped }

/// 一本书的批量换源预览。本地书记为跳过，没有同名结果记为未找到。
class BatchSourceChangeItem {
  const BatchSourceChangeItem({
    required this.book,
    required this.status,
    this.candidate,
  });

  final Book book;
  final BatchSourceChangeStatus status;
  final Book? candidate;
}

class BatchSourceChangeResult {
  const BatchSourceChangeResult({
    required this.changed,
    required this.failed,
    required this.skipped,
  });

  final int changed;
  final int failed;
  final int skipped;
}

/// 在一次搜索结果里挑出和书架书同名、且不是当前书源的那一本。
///
/// 开启作者过滤时，候选作者必须包含原作者。多本命中时优先章节更多的目录。
Book? pickBatchSourceCandidate({
  required Book book,
  required Iterable<Book> hits,
  required bool checkAuthor,
}) {
  final titleKey = batchSourceMatchKey(book.title);
  if (titleKey.isEmpty) return null;
  final authorKey = batchSourceMatchKey(book.author);
  Book? best;
  for (final hit in hits) {
    if (hit.sourceId == null || hit.sourceId == book.sourceId) continue;
    if (batchSourceMatchKey(hit.title) != titleKey) continue;
    if (checkAuthor &&
        authorKey.isNotEmpty &&
        !batchSourceMatchKey(hit.author).contains(authorKey)) {
      continue;
    }
    if (best == null || hit.chapters.length > best.chapters.length) best = hit;
  }
  return best;
}

String batchSourceMatchKey(String value) => value.toLowerCase().replaceAll(
  RegExp(r'[\s 　，。！？；：、,.!?;:\-—_《》【】()\[\]]+'),
  '',
);
