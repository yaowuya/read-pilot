import 'book_source.dart';

/// How the source-management list orders rows.
///
/// The names match Legado's source-list sorts: manual order, name, URL,
/// weight, update time (newest first), enabled sources first, then response
/// time (faster first). Equal keys stay in the caller's original order.
enum SourceListSort {
  manual('手动'),
  name('名称'),
  url('网址'),
  weight('权重'),
  updated('更新时间'),
  enabled('启用'),
  respond('响应时间'),
  kind('类型');

  const SourceListSort(this.label);

  final String label;
}

/// Compares two sources for [sort]. Returns `0` when the sort key ties.
int compareBookSources(SourceListSort sort, BookSource left, BookSource right) {
  return switch (sort) {
    SourceListSort.manual => left.customOrder.compareTo(right.customOrder),
    SourceListSort.name => left.name.compareTo(right.name),
    SourceListSort.url => left.id.compareTo(right.id),
    SourceListSort.weight => left.weight.compareTo(right.weight),
    SourceListSort.updated => right.lastUpdateTime.compareTo(
      left.lastUpdateTime,
    ),
    SourceListSort.respond => left.respondTime.compareTo(right.respondTime),
    SourceListSort.enabled => _compareEnabled(left, right),
    SourceListSort.kind => _compareKind(left, right),
  };
}

int _compareKind(BookSource left, BookSource right) {
  final byType = left.type.compareTo(right.type);
  if (byType != 0) return byType;
  return left.name.compareTo(right.name);
}

int _compareEnabled(BookSource left, BookSource right) {
  if (left.enabled != right.enabled) return left.enabled ? -1 : 1;
  return left.name.compareTo(right.name);
}
