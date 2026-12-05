/// 换源面板的搜索开关，对应 Legado 的 `ChangeSourceSettings`。
///
/// Legado 用 `checkAuthor` 过滤同名不同作者的书、用 `loadWordCount` 决定是否
/// 按字数排序；本项目的候选行始终加载章节与字数（换源面板的核心信息），所以
/// 这里不保留 `loadInfo`/`loadToc`/`loadWordCount` 三个「是否加载」开关，而是
/// 直接把「按字数排序」作为一个独立开关暴露出来。
class ChangeSourceSettings {
  const ChangeSourceSettings({
    this.checkAuthor = false,
    this.sortByWordCount = true,
    this.migrateReadingProgress = true,
    this.migrateCover = true,
    this.migrateCategory = true,
    this.migrateRemark = true,
    this.migrateAuthor = true,
    this.deleteCachedChapters = false,
  });

  /// 只保留作者一致（包含关系）的候选，避免把同名不同作者的书写进书架。
  ///
  /// 默认关闭，与 Legado `ChangeSourceSettings.checkAuthor = false` 一致：
  /// 作者写法在不同书源之间常有差异，强制过滤会漏掉可用候选。
  final bool checkAuthor;

  /// 按字数从多到少排序，优先展示内容更完整的书源。
  ///
  /// 比较候选映射章节的实测字数；未知在后，同字数按书源置顶顺序。
  final bool sortByWordCount;

  /// 换到新源后仍停在对应章节。关闭则从新目录第一章开始。
  final bool migrateReadingProgress;

  /// 保留换源前的封面，而不是改用新源封面。
  final bool migrateCover;

  /// 保留换源前的分类。
  final bool migrateCategory;

  /// 保留换源前的简介。
  final bool migrateRemark;

  /// 保留换源前的作者。Legado 默认开启，避免新源把作者写成别名。
  final bool migrateAuthor;

  /// 换源后清掉已缓存正文。目录和进度仍保留。
  final bool deleteCachedChapters;

  ChangeSourceSettings copyWith({
    bool? checkAuthor,
    bool? sortByWordCount,
    bool? migrateReadingProgress,
    bool? migrateCover,
    bool? migrateCategory,
    bool? migrateRemark,
    bool? migrateAuthor,
    bool? deleteCachedChapters,
  }) => ChangeSourceSettings(
    checkAuthor: checkAuthor ?? this.checkAuthor,
    sortByWordCount: sortByWordCount ?? this.sortByWordCount,
    migrateReadingProgress:
        migrateReadingProgress ?? this.migrateReadingProgress,
    migrateCover: migrateCover ?? this.migrateCover,
    migrateCategory: migrateCategory ?? this.migrateCategory,
    migrateRemark: migrateRemark ?? this.migrateRemark,
    migrateAuthor: migrateAuthor ?? this.migrateAuthor,
    deleteCachedChapters: deleteCachedChapters ?? this.deleteCachedChapters,
  );

  factory ChangeSourceSettings.fromJson(Map<String, dynamic> json) =>
      ChangeSourceSettings(
        checkAuthor: json['checkAuthor'] == true,
        sortByWordCount: json['sortByWordCount'] != false,
        migrateReadingProgress: json['migrateReadingProgress'] != false,
        migrateCover: json['migrateCover'] != false,
        migrateCategory: json['migrateCategory'] != false,
        migrateRemark: json['migrateRemark'] != false,
        migrateAuthor: json['migrateAuthor'] != false,
        deleteCachedChapters: json['deleteCachedChapters'] == true,
      );

  Map<String, dynamic> toJson() => {
    'checkAuthor': checkAuthor,
    'sortByWordCount': sortByWordCount,
    'migrateReadingProgress': migrateReadingProgress,
    'migrateCover': migrateCover,
    'migrateCategory': migrateCategory,
    'migrateRemark': migrateRemark,
    'migrateAuthor': migrateAuthor,
    'deleteCachedChapters': deleteCachedChapters,
  };
}
