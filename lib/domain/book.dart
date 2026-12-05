import 'dart:math' as math;

class ReadingPosition {
  const ReadingPosition({this.chapterIndex = 0, this.paragraphIndex = 0});

  final int chapterIndex;
  final int paragraphIndex;

  factory ReadingPosition.fromJson(Map<String, dynamic> json) =>
      ReadingPosition(
        chapterIndex: math.max(0, (json['chapterIndex'] as num?)?.toInt() ?? 0),
        paragraphIndex: math.max(
          0,
          (json['paragraphIndex'] as num?)?.toInt() ?? 0,
        ),
      );

  Map<String, dynamic> toJson() => {
    'chapterIndex': chapterIndex,
    'paragraphIndex': paragraphIndex,
  };
}

class Chapter {
  Chapter({
    required this.id,
    required this.title,
    this.url,
    Iterable<String> paragraphs = const [],
    int? paragraphCount,
    this.vip = false,
    this.paid = false,
    this.volume = false,
    this.updatedAt = '',
  }) : paragraphs = List<String>.unmodifiable(paragraphs),
       _paragraphCount = paragraphCount ?? paragraphs.length;

  final String id;
  final String title;
  final String? url;

  /// True when the source's `isVip` rule matched this chapter.
  ///
  /// The chapter stays in the catalog. This app does not purchase or unlock it.
  final bool vip;

  /// True when the source's `isPay` rule matched. That means already purchased.
  ///
  /// This app still does not buy chapters. A purchased VIP chapter is not locked.
  final bool paid;

  /// True when the source's `isVolume` rule matched this row.
  final bool volume;

  /// Text from the source's toc `updateTime` rule. Empty when the rule is absent.
  final String updatedAt;

  /// Catalog title plus volume, paid marks, and the source update time.
  String get catalogLabel => catalogLabelWithTitle(title);

  /// Append the original catalog metadata to a display-only title.
  String catalogLabelWithTitle(String displayTitle) {
    final marks = [
      if (volume) '卷',
      if (vip && !paid) '付费',
      if (paid) '已购',
      if (updatedAt.trim().isNotEmpty) updatedAt.trim(),
    ];
    if (marks.isEmpty) return displayTitle;
    return '$displayTitle · ${marks.join(' · ')}';
  }

  final List<String> paragraphs;
  final int _paragraphCount;

  /// 正文长度。书架摘要只有计数、没有段落文本时，进度仍用这个数。
  int get paragraphCount =>
      paragraphs.isNotEmpty ? paragraphs.length : _paragraphCount;

  bool get isCached => paragraphs.isNotEmpty;

  Chapter withParagraphs(List<String> value, {String? displayTitle}) => Chapter(
    id: id,
    title: displayTitle ?? title,
    url: url,
    paragraphs: value,
    vip: vip,
    paid: paid,
    volume: volume,
    updatedAt: updatedAt,
  );

  factory Chapter.fromJson(Map<String, dynamic> json) => Chapter(
    id: json['id'] as String,
    title: json['title'] as String,
    url: json['url'] as String?,
    paragraphs: (json['paragraphs'] as List? ?? const []).cast<String>(),
    paragraphCount: (json['paragraphCount'] as num?)?.toInt(),
    vip: json['vip'] == true,
    paid: json['paid'] == true,
    volume: json['volume'] == true,
    updatedAt: json['updatedAt'] is String ? json['updatedAt'] as String : '',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    if (url != null) 'url': url,
    'paragraphs': paragraphs,
    if (vip) 'vip': true,
    if (paid) 'paid': true,
    if (volume) 'volume': true,
    if (updatedAt.trim().isNotEmpty) 'updatedAt': updatedAt,
  };
}

class Book {
  Book({
    required String id,
    required String title,
    required String author,
    required String description,
    required String category,
    required int coverStyle,
    required String sourceLabel,
    required DateTime addedAt,
    bool isExcerpt = false,
    String provenance = '',
    String? sourceId,
    String? url,
    String? coverUrl,
    String latestChapter = '',
    String wordCount = '',
    String updatedAt = '',
    Iterable<Chapter> chapters = const [],
    ReadingPosition position = const ReadingPosition(),
    DateTime? lastOpenedAt,
    bool finished = false,
  }) : this._(
         id: id,
         title: title,
         author: author,
         description: description,
         category: category,
         coverStyle: coverStyle,
         sourceLabel: sourceLabel,
         addedAt: addedAt,
         isExcerpt: isExcerpt,
         provenance: provenance,
         sourceId: sourceId,
         url: url,
         coverUrl: coverUrl,
         latestChapter: latestChapter,
         wordCount: wordCount,
         updatedAt: updatedAt,
         chapters: List<Chapter>.unmodifiable(chapters),
         position: position,
         lastOpenedAt: lastOpenedAt,
         finished: finished,
       );

  Book._({
    required this.id,
    required this.title,
    required this.author,
    required this.description,
    required this.category,
    required this.coverStyle,
    required this.sourceLabel,
    required this.addedAt,
    required this.isExcerpt,
    required this.provenance,
    required this.sourceId,
    required this.url,
    required this.coverUrl,
    required this.latestChapter,
    required this.wordCount,
    required this.updatedAt,
    required this.chapters,
    required this.position,
    required this.lastOpenedAt,
    required this.finished,
  });

  final String id;
  final String title;
  final String author;
  final String description;
  final String category;
  final int coverStyle;
  final String sourceLabel;
  final DateTime addedAt;
  final bool isExcerpt;
  final String provenance;
  final String? sourceId;
  final String? url;
  final String? coverUrl;

  /// Title from the source's `lastChapter` rule. Empty when the rule is absent.
  final String latestChapter;

  /// Display text from the source's `wordCount` rule. Empty when the rule is absent.
  final String wordCount;

  /// Display text from the source's search or detail `updateTime` rule.
  final String updatedAt;
  final List<Chapter> chapters;
  final ReadingPosition position;
  final DateTime? lastOpenedAt;
  final bool finished;

  /// Last imported chapter when the catalog is loaded; otherwise [latestChapter].
  String get displayedLatestChapter {
    if (chapters.isNotEmpty) {
      final title = chapters.last.title.trim();
      if (title.isNotEmpty) return title;
    }
    return latestChapter.trim();
  }

  /// Next linked catalog row, wrapping to the first linked row at the end.
  /// A volume heading without a URL cannot be a content pagination boundary.
  String? followingChapterUrl(int index) {
    if (index < 0 || index >= chapters.length) return null;
    for (var offset = 1; offset < chapters.length; offset++) {
      final url = chapters[(index + offset) % chapters.length].url;
      if (url != null && url.isNotEmpty) return url;
    }
    return null;
  }

  bool get isRemote => sourceId != null;
  bool get hasStarted => lastOpenedAt != null;
  int get cachedChapters =>
      chapters.where((chapter) => chapter.isCached).length;

  double get progress {
    if (finished) return 1;
    if (!hasStarted || chapters.isEmpty) return 0;
    final index = position.chapterIndex.clamp(0, chapters.length - 1);
    final count = chapters[index].paragraphCount;
    final fraction = count == 0 ? 0.0 : position.paragraphIndex / count;
    return ((index + fraction.clamp(0, 1)) / chapters.length).clamp(0, 1);
  }

  String get progressLabel => finished
      ? '已读完'
      : hasStarted
      ? '已读 ${(progress * 100).round()}%'
      : '未读';

  Book copyWith({
    String? title,
    String? author,
    String? description,
    List<Chapter>? chapters,
    ReadingPosition? position,
    String? category,
    String? latestChapter,
    String? wordCount,
    String? updatedAt,
    DateTime? lastOpenedAt,
    DateTime? addedAt,
    bool? finished,
    String? coverUrl,
  }) => Book._(
    id: id,
    title: title ?? this.title,
    author: author ?? this.author,
    description: description ?? this.description,
    category: category ?? this.category,
    coverStyle: coverStyle,
    sourceLabel: sourceLabel,
    addedAt: addedAt ?? this.addedAt,
    isExcerpt: isExcerpt,
    provenance: provenance,
    sourceId: sourceId,
    url: url,
    coverUrl: coverUrl ?? this.coverUrl,
    latestChapter: latestChapter ?? this.latestChapter,
    wordCount: wordCount ?? this.wordCount,
    updatedAt: updatedAt ?? this.updatedAt,
    chapters: chapters == null
        ? this.chapters
        : List<Chapter>.unmodifiable(chapters),
    position: position ?? this.position,
    lastOpenedAt: lastOpenedAt ?? this.lastOpenedAt,
    finished: finished ?? this.finished,
  );

  /// Rebinds a shelf record to a loaded remote result while preserving user state.
  /// Requires a remote replacement with a book URL; owns an immutable chapter copy.
  Book rebindSource(Book replacement, {required ReadingPosition position}) {
    if (!replacement.isRemote || replacement.url == null) {
      throw ArgumentError.value(replacement, 'replacement', 'must be remote');
    }
    return Book._(
      id: id,
      title: replacement.title.isEmpty ? title : replacement.title,
      author: replacement.author.isEmpty ? author : replacement.author,
      description: replacement.description.isEmpty
          ? description
          : replacement.description,
      category: replacement.category,
      coverStyle: coverStyle,
      sourceLabel: replacement.sourceLabel,
      addedAt: addedAt,
      isExcerpt: replacement.isExcerpt,
      provenance: replacement.provenance,
      sourceId: replacement.sourceId,
      url: replacement.url,
      coverUrl: replacement.coverUrl ?? coverUrl,
      latestChapter: replacement.latestChapter.trim().isEmpty
          ? latestChapter
          : replacement.latestChapter,
      wordCount: replacement.wordCount.trim().isEmpty
          ? wordCount
          : replacement.wordCount,
      updatedAt: replacement.updatedAt.trim().isEmpty
          ? updatedAt
          : replacement.updatedAt,
      chapters: List<Chapter>.unmodifiable(replacement.chapters),
      position: position,
      lastOpenedAt: lastOpenedAt,
      finished: finished,
    );
  }

  factory Book.fromJson(Map<String, dynamic> json) => Book(
    id: json['id'] as String,
    title: json['title'] as String,
    author: json['author'] as String? ?? '佚名',
    description: json['description'] as String? ?? '',
    category: json['category'] as String? ?? '文学',
    coverStyle: (json['coverStyle'] as num?)?.toInt() ?? 0,
    sourceLabel: json['sourceLabel'] as String? ?? '本地导入',
    addedAt: DateTime.parse(json['addedAt'] as String),
    isExcerpt: json['isExcerpt'] == true,
    provenance: json['provenance'] as String? ?? '',
    sourceId: json['sourceId'] as String?,
    url: json['url'] as String?,
    coverUrl: json['coverUrl'] as String?,
    latestChapter: json['latestChapter'] as String? ?? '',
    wordCount: json['wordCount'] is String ? json['wordCount'] as String : '',
    updatedAt: json['updatedAt'] is String ? json['updatedAt'] as String : '',
    chapters: (json['chapters'] as List? ?? []).map(
      (item) => Chapter.fromJson(Map<String, dynamic>.from(item as Map)),
    ),
    position: ReadingPosition.fromJson(
      Map<String, dynamic>.from(json['position'] as Map? ?? {}),
    ),
    lastOpenedAt: json['lastOpenedAt'] == null
        ? null
        : DateTime.parse(json['lastOpenedAt'] as String),
    finished: json['finished'] == true,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'author': author,
    'description': description,
    'category': category,
    'coverStyle': coverStyle,
    'sourceLabel': sourceLabel,
    'addedAt': addedAt.toIso8601String(),
    'isExcerpt': isExcerpt,
    'provenance': provenance,
    if (sourceId != null) 'sourceId': sourceId,
    if (url != null) 'url': url,
    if (coverUrl != null) 'coverUrl': coverUrl,
    if (latestChapter.trim().isNotEmpty) 'latestChapter': latestChapter,
    if (wordCount.trim().isNotEmpty) 'wordCount': wordCount,
    if (updatedAt.trim().isNotEmpty) 'updatedAt': updatedAt,
    'chapters': chapters.map((chapter) => chapter.toJson()).toList(),
    'position': position.toJson(),
    if (lastOpenedAt != null) 'lastOpenedAt': lastOpenedAt!.toIso8601String(),
    'finished': finished,
  };
}

class Bookmark {
  const Bookmark({
    required this.id,
    required this.bookId,
    required this.chapterIndex,
    required this.paragraphIndex,
    required this.quote,
    required this.note,
    required this.createdAt,
    this.sourceId,
    this.chapterId,
    this.paragraphFingerprint,
  });

  final String id;
  final String bookId;
  final int chapterIndex;
  final int paragraphIndex;
  final String quote;
  // Optional for legacy positional bookmarks; new excerpts retain their source.
  final String? sourceId;
  final String? chapterId;
  final String? paragraphFingerprint;
  final String note;
  final DateTime createdAt;

  /// Moves only the logical anchor, preserving identity, quote, note, and date.
  Bookmark copyWithPosition({
    required int chapterIndex,
    required int paragraphIndex,
  }) => Bookmark(
    id: id,
    bookId: bookId,
    chapterIndex: chapterIndex,
    paragraphIndex: paragraphIndex,
    quote: quote,
    sourceId: sourceId,
    chapterId: chapterId,
    paragraphFingerprint: paragraphFingerprint,
    note: note,
    createdAt: createdAt,
  );

  factory Bookmark.fromJson(Map<String, dynamic> json) => Bookmark(
    id: json['id'] as String,
    bookId: json['bookId'] as String,
    chapterIndex: (json['chapterIndex'] as num).toInt(),
    paragraphIndex: (json['paragraphIndex'] as num).toInt(),
    quote: json['quote'] as String,
    sourceId: json['sourceId'] as String?,
    chapterId: json['chapterId'] as String?,
    paragraphFingerprint: json['paragraphFingerprint'] as String?,
    note: json['note'] as String? ?? '',
    createdAt: DateTime.parse(json['createdAt'] as String),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'bookId': bookId,
    'chapterIndex': chapterIndex,
    'paragraphIndex': paragraphIndex,
    'quote': quote,
    if (sourceId != null) 'sourceId': sourceId,
    if (chapterId != null) 'chapterId': chapterId,
    if (paragraphFingerprint != null)
      'paragraphFingerprint': paragraphFingerprint,
    'note': note,
    'createdAt': createdAt.toIso8601String(),
  };
}
