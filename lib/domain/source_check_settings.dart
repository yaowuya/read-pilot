enum SourceCheckInterval {
  off('关闭'),
  sixHours('每 6 小时', Duration(hours: 6)),
  daily('每天', Duration(days: 1));

  const SourceCheckInterval(this.label, [this.duration]);

  final String label;
  final Duration? duration;
}

typedef SourceCheckSchedule = ({DateTime startedAt, String? cursor});

/// What a book-source health check is allowed to probe, and for how long.
///
/// Ported from Legado's `CheckSourceSettings`
/// (`app/src/main/java/io/legado/app/data/repository/CheckSourceSettingsRepository.kt`),
/// which stores `timeoutMillis` (default `180_000`) plus one switch per stage.
/// The switches exist because some sources legitimately have no search URL or no
/// discover rules; checking them anyway would mark a working source as broken.
///
/// Legado refuses to save settings with `timeoutMillis <= 0` or with both search
/// and discover checks disabled, because such a check can never prove anything.
/// [SourceCheckSettings] enforces the same two rules in [copyWith] callers by
/// exposing [isUsable] and keeping construction total.
class SourceCheckSettings {
  const SourceCheckSettings({
    this.timeout = const Duration(seconds: 180),
    this.checkSearch = true,
    this.checkExplore = true,
    this.checkInfo = true,
    this.checkCatalog = true,
    this.checkContent = true,
    this.searchKeyword = defaultSearchKeyword,
    this.monitorInterval = SourceCheckInterval.off,
    this.retryTransientRequests = false,
  });

  /// Keyword used for the search stage. Legado's check takes one too, and
  /// substitutes its default when the field is blank.
  static const defaultSearchKeyword = '健康检查';
  static const maxSearchKeywordLength = 40;

  /// Overall budget for one source, matching Legado's `withTimeout(timeoutMillis)`.
  final Duration timeout;

  /// Probe `searchUrl` and the first search result.
  final bool checkSearch;

  /// Probe the first discover category.
  final bool checkExplore;

  /// Load the candidate book's detail page (title/author/cover rules).
  final bool checkInfo;

  /// Load the candidate book's chapter list. File-type sources are skipped,
  /// exactly like Legado's `if (settings.checkCategory && bookSourceType != file)`.
  final bool checkCatalog;

  /// Load the first chapter's body.
  final bool checkContent;

  /// Search word for the search stage. Never empty.
  final String searchKeyword;

  /// Opt-in schedule for checks while the application is running.
  final SourceCheckInterval monitorInterval;
  final bool retryTransientRequests;

  /// Trims [value], drops control characters, and falls back to
  /// [defaultSearchKeyword] when nothing remains. Longer text is cut to
  /// [maxSearchKeywordLength] characters.
  static String normalizeSearchKeyword(String value) {
    final cleaned = value.trim().replaceAll(RegExp(r'[\u0000-\u001F]'), '');
    if (cleaned.isEmpty) return defaultSearchKeyword;
    final runes = cleaned.runes.toList();
    if (runes.length <= maxSearchKeywordLength) return cleaned;
    return String.fromCharCodes(runes.take(maxSearchKeywordLength));
  }

  /// Whether the settings would let a check prove anything at all.
  ///
  /// Mirrors Legado's validation: at least one entry point must be enabled.
  bool get isUsable => checkSearch || checkExplore;

  SourceCheckSettings copyWith({
    Duration? timeout,
    bool? checkSearch,
    bool? checkExplore,
    bool? checkInfo,
    bool? checkCatalog,
    bool? checkContent,
    String? searchKeyword,
    SourceCheckInterval? monitorInterval,
    bool? retryTransientRequests,
  }) => SourceCheckSettings(
    timeout: timeout ?? this.timeout,
    checkSearch: checkSearch ?? this.checkSearch,
    checkExplore: checkExplore ?? this.checkExplore,
    checkInfo: checkInfo ?? this.checkInfo,
    checkCatalog: checkCatalog ?? this.checkCatalog,
    checkContent: checkContent ?? this.checkContent,
    searchKeyword: searchKeyword == null
        ? this.searchKeyword
        : normalizeSearchKeyword(searchKeyword),
    monitorInterval: monitorInterval ?? this.monitorInterval,
    retryTransientRequests:
        retryTransientRequests ?? this.retryTransientRequests,
  );

  /// Reads stored settings, falling back to the defaults for every missing or
  /// malformed field so an older profile keeps working after an upgrade.
  factory SourceCheckSettings.fromJson(Map<String, dynamic> json) {
    final millis = json['timeoutMillis'];
    final timeout = millis is num && millis > 0
        ? Duration(milliseconds: millis.toInt())
        : const Duration(seconds: 180);
    bool flag(String key) => json[key] is bool ? json[key] as bool : true;
    return SourceCheckSettings(
      timeout: timeout,
      checkSearch: flag('checkSearch'),
      checkExplore: flag('checkExplore'),
      checkInfo: flag('checkInfo'),
      checkCatalog: flag('checkCatalog'),
      checkContent: flag('checkContent'),
      searchKeyword: json['searchKeyword'] is String
          ? normalizeSearchKeyword(json['searchKeyword'] as String)
          : defaultSearchKeyword,
      monitorInterval: SourceCheckInterval.values.firstWhere(
        (interval) => interval.name == json['monitorInterval'],
        orElse: () => SourceCheckInterval.off,
      ),
      retryTransientRequests: json['retryTransientRequests'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'timeoutMillis': timeout.inMilliseconds,
    'checkSearch': checkSearch,
    'checkExplore': checkExplore,
    'checkInfo': checkInfo,
    'checkCatalog': checkCatalog,
    'checkContent': checkContent,
    'searchKeyword': searchKeyword,
    'monitorInterval': monitorInterval.name,
    'retryTransientRequests': retryTransientRequests,
  };
}
