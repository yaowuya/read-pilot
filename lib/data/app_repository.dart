import 'dart:convert';
import 'dart:typed_data';

import 'package:sembast/utils/database_utils.dart';

import '../domain/book.dart';
import '../domain/book_source.dart';
import '../domain/change_source_settings.dart';
import '../domain/explore_kind.dart';
import '../domain/reader_settings.dart';
import '../domain/local_backup_options.dart';
import '../domain/reader_style_preset.dart';
import '../domain/reader_mark.dart';
import '../domain/reading_activity.dart';
import '../domain/rss_source_definition.dart';
import '../domain/shelf_group.dart';
import '../domain/source_check_settings.dart';
import '../domain/source_list_sort.dart';
import '../domain/source_health.dart';
import '../domain/source_health_history.dart';
import '../domain/source_import.dart';
import '../domain/source_subscription.dart';
import '../domain/source_switch_candidate.dart';
import '../services/book_text_rules.dart';
import '../services/encrypted_local_backup.dart';
import '../services/local_backup.dart';
import '../services/rss_source_importer.dart';
import '../services/source_runtime/content_normalizer.dart';
import '../services/source_runtime/network_address_policy.dart';
import '../services/source_subscription_importer.dart';
import 'sample_catalog.dart';

class AppRepository {
  AppRepository(this.database);

  /// 冷启动先挂内存库展示书架摘要，书库打开后再换成这个字段指向的本地库。
  Database database;
  final _books = stringMapStoreFactory.store('books');
  final _notes = stringMapStoreFactory.store('bookmarks');
  final _readerMarks = stringMapStoreFactory.store('reader_marks');
  final _readingActivity = stringMapStoreFactory.store('reading_activity');
  final _shelfGroups = stringMapStoreFactory.store('shelf_groups');
  final _textRules = stringMapStoreFactory.store('book_text_rules');
  final _readerStylePresets = stringMapStoreFactory.store(
    'reader_style_presets',
  );
  final _sources = stringMapStoreFactory.store('sources');
  final _rssSources = stringMapStoreFactory.store('rss_sources');
  final _sourceStates = stringMapStoreFactory.store('source_state');
  final _sourceHealthHistory = intMapStoreFactory.store(
    'source_health_history',
  );
  final _sourceExploreInfo = stringMapStoreFactory.store('source_explore_info');
  final _sourceSwitchCandidateCaches = stringMapStoreFactory.store(
    'source_switch_candidate_cache',
  );
  final _meta = stringMapStoreFactory.store('meta');

  /// Bumped whenever stored chapter text must be re-derived on open.
  static const _contentSplitVersion = 1;

  /// True only when no store in the open database contains a record. An
  /// unseeded library can still contain books, settings or imported sources.
  bool get isEmpty => getNonEmptyStoreNames(database).isEmpty;

  // Older versions recorded 'seed' even after every example was removed.
  // Treat that as an existing library: never show onboarding again or refill it.
  Future<bool> hasLibraryChoice() => _meta.record('seed').exists(database);

  Future<void> chooseInitialLibrary(Iterable<Book> examples) =>
      database.transaction((transaction) async {
        final choice = _meta.record('seed');
        if (await choice.exists(transaction)) return;
        for (final book in examples) {
          final slot = _books.record(book.id);
          if (!await slot.exists(transaction)) {
            await slot.put(
              transaction,
              book.copyWith(addedAt: DateTime.now()).toJson(),
            );
          }
        }
        await choice.put(transaction, {'version': 2});
      });

  /// Headless/sample-library callers retain their existing seeded start; the
  /// interactive app defers this decision until the reader presses a button.
  Future<void> initialize({bool deferLibraryChoice = false}) async {
    if (!deferLibraryChoice && !await hasLibraryChoice()) {
      await chooseInitialLibrary((await loadSampleCatalog()).take(3));
    }
    // Whitespace alone cannot prove that a cached chapter needs re-splitting.
    final contentSplit = await _meta.record('contentSplit').get(database);
    if (contentSplit?['requested'] == true) {
      await _migrateCachedParagraphs();
    }
  }

  /// Chapters cached before gap-aware splitting hold a whole chapter in one
  /// paragraph. Re-split them once and move each saved anchor onto the
  /// sub-paragraph that replaced it, so reading position and notes never jump.
  Future<void> _migrateCachedParagraphs() async {
    final marker = _meta.record('contentSplit');
    final stored = await marker.get(database);
    if ((stored?['version'] as num?)?.toInt() == _contentSplitVersion) return;
    const normalizer = ContentNormalizer();
    await database.transaction((transaction) async {
      final moved = <String, Map<int, Map<int, int>>>{};
      for (final record in await _books.find(transaction)) {
        final json = Map<String, dynamic>.from(record.value);
        final chapters = json['chapters'] as List? ?? const [];
        final remaps = <int, Map<int, int>>{};
        final updated = <Map<String, dynamic>>[];
        for (var index = 0; index < chapters.length; index++) {
          final chapter = Map<String, dynamic>.from(chapters[index] as Map);
          final paragraphs = (chapter['paragraphs'] as List? ?? const [])
              .cast<String>();
          if (paragraphs.isEmpty) {
            updated.add(chapter);
            continue;
          }
          final split = <String>[];
          final remap = <int, int>{};
          for (var offset = 0; offset < paragraphs.length; offset++) {
            final parts = normalizer.splitParagraphs(
              paragraphs[offset],
              decode: false,
            );
            if (parts.isEmpty) continue;
            remap[offset] = split.length;
            split.addAll(parts);
          }
          if (split.length == paragraphs.length) {
            updated.add(chapter);
            continue;
          }
          remaps[index] = remap;
          updated.add({...chapter, 'paragraphs': split});
        }
        if (remaps.isEmpty) continue;
        moved[record.key] = remaps;
        final position = Map<String, dynamic>.from(
          json['position'] as Map? ?? const {},
        );
        final chapterIndex = (position['chapterIndex'] as num?)?.toInt() ?? 0;
        final paragraphIndex =
            (position['paragraphIndex'] as num?)?.toInt() ?? 0;
        await _books.record(record.key).put(transaction, {
          ...json,
          'chapters': updated,
          'position': {
            ...position,
            'paragraphIndex':
                remaps[chapterIndex]?[paragraphIndex] ?? paragraphIndex,
          },
        });
      }
      for (final record in await _notes.find(transaction)) {
        final remaps = moved[record.value['bookId']];
        if (remaps == null) continue;
        final chapterIndex =
            (record.value['chapterIndex'] as num?)?.toInt() ?? 0;
        final paragraphIndex =
            (record.value['paragraphIndex'] as num?)?.toInt() ?? 0;
        final target = remaps[chapterIndex]?[paragraphIndex];
        if (target == null || target == paragraphIndex) continue;
        await _notes.record(record.key).update(transaction, {
          'paragraphIndex': target,
        });
      }
      await marker.put(transaction, {'version': _contentSplitVersion});
    });
  }

  Future<List<Book>> books() async => [
    for (final record in await _books.find(database))
      Book.fromJson(Map<String, dynamic>.from(record.value)),
  ];

  /// Returns the unexpired source-switch snapshot stored for [bookId].
  ///
  /// The snapshot is book-scoped on purpose: a completed source switch, a moved
  /// reading position and a different target chapter must all keep reusing the
  /// candidate list the user already loaded instead of scanning every source
  /// again. Only unreadable or expired records are removed here.
  Future<SourceCandidateCache?> sourceCandidateCache(
    String bookId, {
    DateTime? now,
  }) => database.transaction((transaction) async {
    final record = _sourceSwitchCandidateCaches.record(
      SourceCandidateCache.recordKey(bookId),
    );
    final stored = await record.get(transaction);
    final cache = _freshCandidateCache(stored, bookId, now ?? DateTime.now());
    // Cleanup shares the read transaction so it cannot delete a newer switch.
    if (cache == null && stored != null) await record.delete(transaction);
    return cache;
  });

  SourceCandidateCache? _freshCandidateCache(
    Map<String, Object?>? stored,
    String bookId,
    DateTime now,
  ) {
    if (stored == null) return null;
    try {
      final cache = SourceCandidateCache.fromJson(
        Map<String, dynamic>.from(stored),
      );
      return cache.bookId == bookId && cache.isFreshAt(now) ? cache : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// Saves the source-switch snapshot for its book.
  ///
  /// Returns false when the book is gone or when the write must be skipped:
  /// a slow search started before a manual refresh must not overwrite a newer
  /// result (equal request-start times keep the first saved snapshot), and an
  /// incomplete manual refresh must not replace the snapshot the
  /// user already has. An incomplete result still seeds a book without any
  /// snapshot yet — otherwise a book whose source list always contains a few
  /// dead sources would never cache anything and would rescan on every open.
  /// When [requireInstalledCandidateSources] is true, the transaction also
  /// rejects a refresh whose candidates were all deleted or disabled mid-load.
  /// [requireOriginBinding] prevents a late search for the old source from
  /// overwriting the candidate list saved by a successful switch.
  Future<bool> saveSourceCandidateCache(
    SourceCandidateCache cache, {
    bool replaceFreshExisting = true,
    bool requireInstalledCandidateSources = false,
    bool requireOriginBinding = false,
    DateTime? now,
  }) async {
    final checkedAt = now ?? DateTime.now();
    return database.transaction((transaction) async {
      final book = await _books.record(cache.bookId).get(transaction);
      if (book == null ||
          (requireOriginBinding && book['sourceId'] != cache.originSourceId)) {
        return false;
      }
      var snapshot = cache;
      if (requireInstalledCandidateSources && cache.entries.isNotEmpty) {
        final installed = await _enabledCandidateEntries(
          transaction,
          cache.entries,
        );
        // If an in-flight refresh now contains only sources that were deleted
        // or disabled, do not resurrect a fresh authoritative empty snapshot.
        // A delete that follows this transaction will prune it atomically too.
        if (installed.isEmpty) return false;
        if (installed.length != cache.entries.length) {
          snapshot = cache.copyWith(entries: installed);
        }
      }
      final key = SourceCandidateCache.recordKey(snapshot.bookId);
      final record = _sourceSwitchCandidateCaches.record(key);
      final existing = _freshCandidateCache(
        await record.get(transaction),
        snapshot.bookId,
        checkedAt,
      );
      if (existing != null &&
          (!replaceFreshExisting ||
              !existing.loadedAt.isBefore(snapshot.loadedAt))) {
        return false;
      }
      await record.put(transaction, snapshot.toJson());
      return true;
    });
  }

  Future<List<SourceCandidateCacheEntry>> _enabledCandidateEntries(
    DatabaseClient client,
    Iterable<SourceCandidateCacheEntry> entries,
  ) async {
    final enabled = <String, bool>{};
    final available = <SourceCandidateCacheEntry>[];
    for (final entry in entries) {
      final sourceId = entry.candidate.sourceId;
      if (sourceId == null) continue;
      if (!enabled.containsKey(sourceId)) {
        final source = await _sources.record(sourceId).get(client);
        enabled[sourceId] = source != null && source['enabled'] != false;
      }
      if (enabled[sourceId]!) available.add(entry);
    }
    return available;
  }

  Future<List<ShelfGroup>> shelfGroups() => _orderedShelfGroups(database);

  Future<List<ShelfGroup>> _orderedShelfGroups(DatabaseClient client) async {
    final groups = [
      for (final record in await _shelfGroups.find(client))
        ShelfGroup.fromJson(
          record.key,
          Map<String, dynamic>.from(record.value),
        ),
    ];
    groups.sort((a, b) {
      if (a.order != b.order) {
        if (a.order == null) return 1;
        if (b.order == null) return -1;
        return a.order!.compareTo(b.order!);
      }
      final order = a.createdAt.compareTo(b.createdAt);
      return order != 0 ? order : a.id.compareTo(b.id);
    });
    return groups;
  }

  static String _groupName(String value) {
    final name = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty || name.runes.length > 24) {
      throw const FormatException('分组名称需为 1–24 个字。');
    }
    return name;
  }

  Future<ShelfGroup> createShelfGroup(
    String value, {
    Set<String> moveBooks = const {},
  }) async {
    final name = _groupName(value);
    final selected = Set<String>.unmodifiable(moveBooks);
    return database.transaction((transaction) async {
      final existing = await _shelfGroups.find(transaction);
      if (existing.length >= 32) throw StateError('最多可创建 32 个分组。');
      if (existing.any(
        (item) =>
            (item.value['name'] as String).toLowerCase() == name.toLowerCase(),
      )) {
        throw StateError('已存在同名分组。');
      }
      final now = DateTime.now();
      var id = 'group-${now.microsecondsSinceEpoch.toRadixString(36)}';
      while (await _shelfGroups.record(id).exists(transaction)) {
        id = '${id}_';
      }
      final group = ShelfGroup(
        id: id,
        name: name,
        createdAt: now,
        bookIds: selected,
      );
      await _shelfGroups.record(id).put(transaction, group.toJson());
      if (selected.isNotEmpty) {
        await _moveShelfBooks(transaction, selected, id);
      }
      return group;
    });
  }

  /// Replace ownership only for explicitly picked books. Unrelated legacy
  /// memberships are not normalized, even when they share one of these groups.
  Future<void> moveShelfBooks(Set<String> ids, {String? target}) {
    final selected = Set<String>.unmodifiable(ids);
    return database.transaction(
      (txn) => _moveShelfBooks(txn, selected, target),
    );
  }

  Future<void> _moveShelfBooks(
    Transaction txn,
    Set<String> ids,
    String? target,
  ) async {
    if (target != null && !await _shelfGroups.record(target).exists(txn)) {
      throw StateError('分组已不存在。');
    }
    for (final id in ids) {
      if (!await _books.record(id).exists(txn)) throw StateError('书籍已移出书架。');
    }
    for (final group in await _shelfGroups.find(txn)) {
      final members = Set<String>.from(
        group.value['bookIds'] as List? ?? const [],
      );
      final before = members.length;
      if (group.key == target) {
        members.addAll(ids);
      } else {
        members.removeAll(ids);
      }
      if (members.length != before) {
        await _shelfGroups.record(group.key).update(txn, {
          'bookIds': members.toList(),
        });
      }
    }
  }

  Future<void> shiftShelfGroup(String id, int step) async {
    if (step.abs() != 1) throw ArgumentError.value(step, 'step');
    await database.transaction((txn) async {
      final groups = await _orderedShelfGroups(txn);
      final index = groups.indexWhere((g) => g.id == id);
      if (index < 0) throw StateError('分组已不存在。');
      final dest = index + step;
      if (dest < 0 || dest >= groups.length) return;
      groups.insert(dest, groups.removeAt(index));
      for (var i = 0; i < groups.length; i++) {
        if (groups[i].order != i) {
          await _shelfGroups.record(groups[i].id).update(txn, {'order': i});
        }
      }
    });
  }

  Future<void> renameShelfGroup(String id, String value) async {
    final name = _groupName(value);
    await database.transaction((transaction) async {
      if (!await _shelfGroups.record(id).exists(transaction)) {
        throw StateError('分组已不存在。');
      }
      final groups = await _shelfGroups.find(transaction);
      if (groups.any(
        (item) =>
            item.key != id &&
            (item.value['name'] as String).toLowerCase() == name.toLowerCase(),
      )) {
        throw StateError('已存在同名分组。');
      }
      await _shelfGroups.record(id).update(transaction, {'name': name});
    });
  }

  Future<void> deleteShelfGroup(String id) async {
    await database.transaction((transaction) async {
      if (!await _shelfGroups.record(id).exists(transaction)) {
        throw StateError('分组已不存在。');
      }
      await _shelfGroups.record(id).delete(transaction);
    });
  }

  Future<void> setShelfGroupMembership(
    String groupId,
    String bookId,
    bool included,
  ) async {
    await database.transaction((transaction) async {
      if (!await _books.record(bookId).exists(transaction)) {
        throw StateError('书籍已移出书架。');
      }
      final record = _shelfGroups.record(groupId);
      final stored = await record.get(transaction);
      if (stored == null) throw StateError('分组已不存在。');
      final ids = Set<String>.from(
        (stored['bookIds'] as List? ?? const []).cast<String>(),
      );
      if (included ? !ids.add(bookId) : !ids.remove(bookId)) return;
      await record.update(transaction, {'bookIds': ids.toList()});
    });
  }

  static List<BookTextRule> _decodeTextRules(Map<String, dynamic>? stored) {
    final rules = <BookTextRule>[
      for (final raw in (stored?['rules'] as List? ?? const []))
        BookTextRule.fromJson(Map<String, dynamic>.from(raw as Map)),
    ];
    if (rules.length > BookTextRules.maxRulesPerBook) {
      throw StateError('替换规则超出单本书上限。');
    }
    for (final rule in rules) {
      BookTextRules.validate(rule.needle, rule.replacement);
    }
    return rules;
  }

  Future<List<BookTextRule>> textRules(String bookId) async =>
      List<BookTextRule>.unmodifiable(
        _decodeTextRules(await _textRules.record(bookId).get(database)),
      );

  Future<Map<String, List<BookTextRule>>> allTextRules() async =>
      Map<String, List<BookTextRule>>.unmodifiable({
        for (final record in await _textRules.find(database))
          record.key: List<BookTextRule>.unmodifiable(
            _decodeTextRules(record.value),
          ),
      });

  static List<GlobalTextRule> _decodeGlobalTextRules(
    Map<String, dynamic>? stored,
  ) {
    final values = (stored?['rules'] as List?) ?? const [];
    if (values.length > BookTextRules.maxGlobalRules) {
      throw StateError('全局正文替换规则超出上限。');
    }
    return [
      for (final value in values)
        GlobalTextRule.fromJson(Map<String, dynamic>.from(value as Map)),
    ];
  }

  Future<List<GlobalTextRule>> globalTextRules() async => List.unmodifiable(
    _decodeGlobalTextRules(
      await _meta.record('global_text_rules').get(database),
    ),
  );

  Future<List<GlobalTextRule>> changeGlobalTextRules(
    void Function(List<GlobalTextRule>) change,
  ) => database.transaction((transaction) async {
    final record = _meta.record('global_text_rules');
    final rules = _decodeGlobalTextRules(await record.get(transaction));
    change(rules);
    if (rules.length > BookTextRules.maxGlobalRules) {
      throw StateError('最多保存 ${BookTextRules.maxGlobalRules} 条全局正文替换规则。');
    }
    if (rules.isEmpty) {
      await record.delete(transaction);
    } else {
      await record.put(transaction, {
        'rules': [for (final rule in rules) rule.toJson()],
      });
    }
    return List.unmodifiable(rules);
  });

  Future<T> _changeTextRules<T>(
    String bookId,
    T Function(List<BookTextRule> rules) change,
  ) => database.transaction((transaction) async {
    if (!await _books.record(bookId).exists(transaction)) {
      throw StateError('书籍已移出书架。');
    }
    final record = _textRules.record(bookId);
    final rules = _decodeTextRules(await record.get(transaction));
    final result = change(rules);
    if (rules.isEmpty) {
      await record.delete(transaction);
    } else {
      await record.put(transaction, {
        'rules': [for (final rule in rules) rule.toJson()],
      });
    }
    return result;
  });

  Future<BookTextRule> addTextRule(
    String bookId,
    String needle,
    String replacement,
  ) {
    BookTextRules.validate(needle, replacement);
    return _changeTextRules<BookTextRule>(bookId, (rules) {
      if (rules.length >= BookTextRules.maxRulesPerBook) {
        throw StateError('每本书最多添加 ${BookTextRules.maxRulesPerBook} 条替换规则。');
      }
      var id =
          'rule-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
      while (rules.any((rule) => rule.id == id)) {
        id = '${id}_';
      }
      final created = BookTextRule(
        id: id,
        needle: needle,
        replacement: replacement,
      );
      rules.add(created);
      return created;
    });
  }

  Future<void> updateTextRule(
    String bookId,
    String ruleId,
    String needle,
    String replacement,
  ) async {
    BookTextRules.validate(needle, replacement);
    await _changeTextRules<void>(bookId, (rules) {
      final index = rules.indexWhere((rule) => rule.id == ruleId);
      if (index < 0) throw StateError('替换规则已不存在。');
      rules[index] = rules[index].copyWith(
        needle: needle,
        replacement: replacement,
      );
    });
  }

  Future<void> setTextRuleEnabled(
    String bookId,
    String ruleId,
    bool enabled,
  ) async {
    await _changeTextRules<void>(bookId, (rules) {
      final index = rules.indexWhere((rule) => rule.id == ruleId);
      if (index < 0) throw StateError('替换规则已不存在。');
      rules[index] = rules[index].copyWith(enabled: enabled);
    });
  }

  Future<void> moveTextRule(String bookId, String ruleId, int delta) async {
    if (delta != -1 && delta != 1) throw ArgumentError.value(delta, 'delta');
    await _changeTextRules<void>(bookId, (rules) {
      final index = rules.indexWhere((rule) => rule.id == ruleId);
      if (index < 0) throw StateError('替换规则已不存在。');
      final next = index + delta;
      if (next < 0 || next >= rules.length) return;
      final item = rules.removeAt(index);
      rules.insert(next, item);
    });
  }

  Future<void> deleteTextRule(String bookId, String ruleId) async {
    await _changeTextRules<void>(bookId, (rules) {
      if (!rules.any((rule) => rule.id == ruleId)) {
        throw StateError('替换规则已不存在。');
      }
      rules.removeWhere((rule) => rule.id == ruleId);
    });
  }

  Future<void> saveBook(Book book) async {
    await _books.record(book.id).put(database, book.toJson());
  }

  Future<void> saveBooks(Iterable<Book> books) async {
    final values = List<Book>.unmodifiable(books);
    final ids = values.map((book) => book.id).toSet();
    if (ids.length != values.length) {
      throw ArgumentError.value(books, 'books', 'must have unique IDs');
    }
    await database.transaction((transaction) async {
      for (final book in values) {
        await _books.record(book.id).put(transaction, book.toJson());
      }
    });
  }

  Future<void> removeBook(String id) async {
    await database.transaction((transaction) async {
      await _books.record(id).delete(transaction);
      await _notes.delete(
        transaction,
        finder: Finder(filter: Filter.equals('bookId', id)),
      );
      await _readerMarks.delete(
        transaction,
        finder: Finder(filter: Filter.equals('bookId', id)),
      );
      await _readingActivity.delete(
        transaction,
        finder: Finder(filter: Filter.equals('bookId', id)),
      );
      await _textRules.record(id).delete(transaction);
      await _sourceSwitchCandidateCaches.delete(
        transaction,
        finder: Finder(filter: Filter.equals('bookId', id)),
      );
      for (final record in await _shelfGroups.find(transaction)) {
        final ids = (record.value['bookIds'] as List? ?? const [])
            .cast<String>();
        if (!ids.contains(id)) continue;
        await _shelfGroups.record(record.key).update(transaction, {
          'bookIds': [
            for (final member in ids)
              if (member != id) member,
          ],
        });
      }
    });
  }

  /// Updates progress atomically without replacing content or recreating a book.
  /// With expectedBook, rejects a missing or changed source/URL/TOC slot via StateError.
  /// Without it, legacy writes to missing records remain no-ops. Storage errors propagate.
  Future<void> savePosition(
    String id,
    ReadingPosition position, {
    bool? finished,
    Book? expectedBook,
  }) async {
    await database.transaction((transaction) async {
      final record = _books.record(id);
      final json = await record.get(transaction);
      if (json == null) {
        if (expectedBook != null) throw StateError('书籍已移除，阅读进度未保存。');
        return;
      }
      if (expectedBook != null) {
        // Only inspect binding metadata; progress saves must not clone cached text.
        final index = position.chapterIndex;
        final chapters = json['chapters'] as List? ?? const [];
        if (expectedBook.id != id ||
            json['sourceId'] != expectedBook.sourceId ||
            json['url'] != expectedBook.url ||
            index < 0 ||
            index >= expectedBook.chapters.length ||
            index >= chapters.length ||
            (chapters[index] as Map)['id'] != expectedBook.chapters[index].id) {
          throw StateError('书籍来源或章节已变化，旧阅读进度未应用到当前书籍。');
        }
      }
      await record.update(transaction, {
        'position': position.toJson(),
        'lastOpenedAt': DateTime.now().toIso8601String(),
        'finished': ?finished,
      });
    });
  }

  /// Changes only the cover of an existing, still-bound book.
  /// Returns null without writing if removed/rebound; storage errors propagate.
  Future<Book?> updateBookCover(
    String bookId,
    String coverUrl, {
    required String? expectedSourceId,
  }) => database.transaction((transaction) async {
    final json = await _books.record(bookId).get(transaction);
    if (json == null) return null;
    final current = Book.fromJson(Map<String, dynamic>.from(json));
    if (current.sourceId != expectedSourceId) return null;
    final updated = current.copyWith(coverUrl: coverUrl);
    await _books.record(bookId).put(transaction, updated.toJson());
    return updated;
  });

  /// Replaces the source binding and moves note positions atomically. If a
  /// candidate snapshot is supplied, it also remembers the source being left
  /// and candidates discovered before the switch, in the same transaction.
  /// Optional source/position expectations reject stale plans before writing;
  /// note text edits and deletions are preserved.
  Future<void> replaceBookSource(
    Book book,
    Iterable<Bookmark> bookmarks, {
    String? expectedSourceId,
    String? expectedTargetSourceId,
    ReadingPosition? expectedPosition,
    SourceCandidateCache? candidatesSeen,
  }) async {
    await database.transaction((transaction) async {
      final existing = await _books.record(book.id).get(transaction);
      if (existing == null) throw StateError('书籍已移除，未执行换源。');
      final current = Book.fromJson(Map<String, dynamic>.from(existing));
      if (expectedSourceId != null && current.sourceId != expectedSourceId) {
        throw StateError('书籍来源已变化，请重新选择书源。');
      }
      if (expectedTargetSourceId != null) {
        if (book.sourceId != expectedTargetSourceId) {
          throw StateError('目标书源已变化，请重新选择书源。');
        }
        final target = await _sources
            .record(expectedTargetSourceId)
            .get(transaction);
        if (target == null || target['enabled'] == false) {
          throw StateError('目标书源已移除或停用，未执行换源。');
        }
      }
      if (expectedPosition != null &&
          (current.position.chapterIndex != expectedPosition.chapterIndex ||
              current.position.paragraphIndex !=
                  expectedPosition.paragraphIndex)) {
        throw StateError('阅读位置已变化，请重试换源。');
      }
      await _books.record(book.id).put(transaction, book.toJson());
      if (candidatesSeen != null) {
        await _rememberSwitchCandidates(transaction, current, candidatesSeen);
      }
      for (final bookmark in bookmarks) {
        if (bookmark.bookId != book.id) {
          throw ArgumentError.value(
            bookmark.bookId,
            'bookmarks',
            'must belong to ${book.id}',
          );
        }
        // Only move anchors; concurrent note text edits and deletions stay authoritative.
        await _notes.record(bookmark.id).update(transaction, {
          'chapterIndex': bookmark.chapterIndex,
          'paragraphIndex': bookmark.paragraphIndex,
        });
      }
    });
  }

  Future<void> _rememberSwitchCandidates(
    DatabaseClient client,
    Book previous,
    SourceCandidateCache discovered,
  ) async {
    if (discovered.bookId != previous.id ||
        discovered.originSourceId != previous.sourceId) {
      return;
    }
    final record = _sourceSwitchCandidateCaches.record(previous.id);
    final existing = _freshCandidateCache(
      await record.get(client),
      previous.id,
      DateTime.now(),
    );
    final rollback = _previousSourceCandidate(previous);
    final entries = <(String?, String?), SourceCandidateCacheEntry>{};
    // Keep metadata from the first usable entry for each source/book URL. The
    // old shelf record keeps its ID across rebindings, so it isn't a cache key.
    for (final entry in [
      ...?existing?.entries,
      ...discovered.entries,
      ?rollback,
    ]) {
      final key = (entry.candidate.sourceId, entry.candidate.url);
      if (entries[key]?.info == null) entries[key] = entry;
    }
    final available = await _enabledCandidateEntries(client, entries.values);
    final snapshot = (existing ?? discovered).copyWith(entries: available);
    await record.put(client, snapshot.toJson());
  }

  SourceCandidateCacheEntry? _previousSourceCandidate(Book book) {
    final sourceId = book.sourceId;
    final url = book.url;
    if (sourceId == null || url == null || url.isEmpty) return null;
    // Just the address and display fields: switching validates a fresh
    // directory and chapter instead of treating old text as a rollback backup.
    return SourceCandidateCacheEntry(
      candidate: Book(
        id: '$sourceId::$url',
        title: book.title,
        author: book.author,
        description: book.description,
        category: book.category,
        coverStyle: book.coverStyle,
        sourceLabel: book.sourceLabel,
        sourceId: sourceId,
        url: url,
        coverUrl: book.coverUrl,
        addedAt: book.addedAt,
      ),
    );
  }

  /// Caches a chapter only while its original source and TOC slot still match.
  /// Merges the latest record; false means stale/removed and no write occurred.
  /// True means the cache write committed; storage errors propagate.
  Future<bool> cacheChapter(
    String bookId,
    int index,
    Chapter chapter, {
    required String expectedSourceId,
    required String expectedChapterId,
  }) async {
    // A download started before a source switch must not contaminate the new TOC.
    return database.transaction((transaction) async {
      final json = await _books.record(bookId).get(transaction);
      if (json == null) return false;
      final book = Book.fromJson(Map<String, dynamic>.from(json));
      if (index < 0 || index >= book.chapters.length) return false;
      if (book.sourceId != expectedSourceId ||
          book.chapters[index].id != expectedChapterId) {
        return false;
      }
      final chapters = [...book.chapters]..[index] = chapter;
      await _books
          .record(bookId)
          .put(transaction, book.copyWith(chapters: chapters).toJson());
      return true;
    });
  }

  Future<Book> clearCachedChapters(Book expectedBook, List<int> indices) async {
    if (indices.isEmpty ||
        indices.length > 5 ||
        indices.toSet().length != indices.length ||
        indices.any(
          (index) => index < 0 || index >= expectedBook.chapters.length,
        )) {
      throw ArgumentError.value(
        indices,
        'indices',
        'select 1–5 distinct chapters',
      );
    }
    if (!expectedBook.isRemote) throw StateError('本地书籍的正文不能清理。');

    return database.transaction((transaction) async {
      final record = _books.record(expectedBook.id);
      final json = await record.get(transaction);
      if (json == null) throw StateError('书籍已移出书架，缓存未清理。');
      final current = Book.fromJson(Map<String, dynamic>.from(json));
      if (!current.isRemote ||
          current.sourceId != expectedBook.sourceId ||
          current.url != expectedBook.url) {
        throw StateError('书籍来源已变化，缓存未清理。');
      }

      final protected = <int>{current.position.chapterIndex};
      for (final note in await _notes.find(
        transaction,
        finder: Finder(filter: Filter.equals('bookId', expectedBook.id)),
      )) {
        final index = note.value['chapterIndex'];
        if (index is! num) throw StateError('笔记锚点异常，缓存未清理。');
        protected.add(index.toInt());
      }
      final chapters = [...current.chapters];
      for (final index in indices) {
        if (index >= chapters.length ||
            chapters[index].id != expectedBook.chapters[index].id ||
            chapters[index].url != expectedBook.chapters[index].url) {
          throw StateError('章节目录已变化，缓存未清理。');
        }
        if (protected.contains(index)) {
          throw StateError('当前阅读章或有书签的章节不能清理。');
        }
        if (!chapters[index].isCached) {
          throw StateError('所选章节缓存已变化，请重新选择。');
        }
      }
      for (final index in indices) {
        chapters[index] = chapters[index].withParagraphs(const []);
      }
      final updated = current.copyWith(chapters: chapters);
      await record.put(transaction, updated.toJson());
      return updated;
    });
  }

  /// 本机状态不包含在导出备份中，也不会触发 WebDAV 或定时任务。
  Future<LocalBackupOptions> localBackupOptions() async {
    final data = await _meta.record('local_backup_options').get(database);
    return LocalBackupOptions(
      endpoint: data?['endpoint'] as String?,
      automatic: data?['automatic'] == true,
      lastExportRequest: DateTime.tryParse(
        data?['lastExportRequest'] as String? ?? '',
      ),
    );
  }

  /// 分字段合并，避免保存配置时覆盖刚完成的导出时间。
  Future<void> saveBackupEndpoint(String value) async {
    final endpoint = LocalBackupOptions.validateEndpoint(value);
    await _meta.record('local_backup_options').put(database, {
      'endpoint': endpoint,
    }, merge: true);
  }

  /// 只保存偏好，尚无后台云同步服务。
  Future<void> saveAutoBackupPreference(bool value) async {
    await _meta.record('local_backup_options').put(database, {
      'automatic': value,
    }, merge: true);
  }

  /// 平台确认发起文件保存后记录时间；不是目标文件已写入的证明。
  Future<void> recordBackupExportRequest() async {
    await _meta.record('local_backup_options').put(database, {
      'lastExportRequest': DateTime.now().toUtc().toIso8601String(),
    }, merge: true);
  }

  Future<ReaderSettings> settings() async => ReaderSettings.fromJson(
    Map<String, dynamic>.from(
      await _meta.record('settings').get(database) ?? {},
    ),
  );

  Future<void> saveSettings(ReaderSettings settings) async {
    await _meta.record('settings').put(database, settings.toJson());
  }

  Future<ChangeSourceSettings> changeSourceSettings() async =>
      ChangeSourceSettings.fromJson(
        Map<String, dynamic>.from(
          await _meta.record('change_source_settings').get(database) ?? {},
        ),
      );

  Future<void> saveChangeSourceSettings(ChangeSourceSettings settings) async {
    await _meta
        .record('change_source_settings')
        .put(database, settings.toJson());
  }

  /// What a book-source health check is allowed to probe.
  ///
  /// Legado keeps this in its own settings repository; storing it beside the
  /// reader and 换源 preferences keeps every user-tunable value in one place.
  Future<SourceCheckSettings> sourceCheckSettings() async =>
      SourceCheckSettings.fromJson(
        Map<String, dynamic>.from(
          await _meta.record('source_check_settings').get(database) ?? {},
        ),
      );

  Future<SourceListSort> sourceListSort() async {
    final stored = await _meta.record('source_list_sort').get(database);
    final name = stored?['sort'];
    for (final sort in SourceListSort.values) {
      if (sort.name == name) return sort;
    }
    return SourceListSort.manual;
  }

  Future<void> saveSourceListSort(SourceListSort sort) async {
    await _meta.record('source_list_sort').put(database, {
      'sort': sort.name,
    }, merge: true);
  }

  Future<bool> sourceListGroupByDomain() async {
    final stored = await _meta.record('source_list_sort').get(database);
    return stored?['groupByDomain'] == true;
  }

  Future<void> saveSourceListGroupByDomain(bool value) async {
    await _meta.record('source_list_sort').put(database, {
      'groupByDomain': value,
    }, merge: true);
  }

  Future<void> saveSourceCheckSettings(
    SourceCheckSettings settings, {
    SourceCheckSchedule? schedule,
  }) => database.transaction((transaction) async {
    await _meta
        .record('source_check_settings')
        .put(transaction, settings.toJson());
    if (schedule != null) {
      await _writeSourceCheckSchedule(transaction, schedule);
    }
  });

  Stream<SourceCheckInterval> watchSourceCheckInterval() => _meta
      .record('source_check_settings')
      .onSnapshot(database)
      .map(
        (snapshot) =>
            SourceCheckSettings.fromJson(snapshot?.value ?? {}).monitorInterval,
      )
      .distinct();

  Future<SourceCheckSchedule?> sourceCheckSchedule() =>
      _readSourceCheckSchedule(database);

  Future<SourceCheckSchedule?> _readSourceCheckSchedule(
    DatabaseClient client,
  ) async {
    final saved = await _meta.record('source_check_schedule').get(client);
    final startedAt = saved?['startedAt'];
    final date = startedAt is String ? DateTime.tryParse(startedAt) : null;
    if (date == null) return null;
    final cursor = saved?['cursor'];
    return (startedAt: date.toUtc(), cursor: cursor is String ? cursor : null);
  }

  Future<void> _writeSourceCheckSchedule(
    DatabaseClient client,
    SourceCheckSchedule schedule,
  ) async {
    await _meta.record('source_check_schedule').put(client, {
      'startedAt': schedule.startedAt.toUtc().toIso8601String(),
      if (schedule.cursor != null) 'cursor': schedule.cursor,
    });
  }

  /// Advances only the schedule the caller read before queuing its work.
  Future<bool> claimSourceCheckSchedule({
    required SourceCheckInterval interval,
    required SourceCheckSchedule? previous,
    required SourceCheckSchedule next,
  }) => database.transaction((transaction) async {
    final saved = await _meta.record('source_check_settings').get(transaction);
    if (saved?['monitorInterval'] != interval.name ||
        await _readSourceCheckSchedule(transaction) != previous) {
      return false;
    }
    await _writeSourceCheckSchedule(transaction, next);
    return true;
  });

  Future<List<SourceHealthHistoryEntry>> sourceHealthHistory() async {
    final records = await _sourceHealthHistory.find(
      database,
      finder: Finder(
        sortOrders: [SortOrder(Field.key, false)],
        limit: SourceHealthHistoryEntry.maxEntries,
      ),
    );
    final history = <SourceHealthHistoryEntry>[];
    for (final entry in records) {
      try {
        history.add(SourceHealthHistoryEntry.fromJson(entry.value));
      } on FormatException {
        continue;
      } on ArgumentError {
        continue;
      } on TypeError {
        continue;
      }
    }
    return List.unmodifiable(history);
  }

  /// Writes one health-check verdict back onto the source record.
  ///
  /// Legado has no separate health table: `BookSourceCheckRepository` clears the
  /// old verdict, then stores `respondTime`, adds the failing stage tags to
  /// `bookSourceGroup` and prepends a `// Error:` block to `bookSourceComment`.
  /// Doing the same keeps the source row honest across restarts instead of
  /// throwing the diagnosis away when the sheet closes.
  Future<BookSource?> recordSourceHealth({
    required BookSource source,
    required SourceHealthReport report,
    required SourceHealthHistoryEntry history,
    required bool Function() isActive,
  }) => database.transaction((transaction) async {
    final record = _sources.record(source.id);
    final stored = await record.get(transaction);
    if (!isActive() || stored == null) return null;
    final current = BookSource(Map<String, dynamic>.from(stored));
    if (jsonEncode(current.toJson()) != jsonEncode(source.toJson())) {
      return null;
    }

    var updated = current;
    final tags = report.tags;
    if (history.status != SourceHealthStatus.skipped || tags.isNotEmpty) {
      updated = current.removeInvalidGroups().removeErrorComment();
      updated = updated.withRespondTime(report.respondTimeMillis);
      if (tags.isNotEmpty) updated = updated.addGroups(tags);
      final failure = report.failureSummary;
      if (failure != null) updated = updated.addErrorComment(failure);
      await record.put(transaction, updated.toJson());
    }
    await _sourceHealthHistory.add(transaction, history.toJson());
    await _sourceHealthHistory.delete(
      transaction,
      finder: Finder(
        sortOrders: [SortOrder(Field.key, false)],
        offset: SourceHealthHistoryEntry.maxEntries,
      ),
    );
    return updated;
  });

  static String _stylePresetName(String value) {
    final name = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty || name.runes.length > 24) {
      throw const FormatException('样式预设名称需为 1–24 个字符。');
    }
    return name;
  }

  Future<List<ReaderStylePreset>> readerStylePresets() async {
    final presets = [
      for (final record in await _readerStylePresets.find(database))
        ReaderStylePreset.fromJson(
          record.key,
          Map<String, dynamic>.from(record.value),
        ),
    ];
    presets.sort((a, b) {
      final order = a.createdAt.compareTo(b.createdAt);
      return order != 0 ? order : a.id.compareTo(b.id);
    });
    return presets;
  }

  Future<ReaderStylePreset> saveReaderStylePreset(
    String value,
    ReaderSettings settings,
  ) {
    final name = _stylePresetName(value);
    return database.transaction((transaction) async {
      final records = await _readerStylePresets.find(transaction);
      if (records.length >= 10) {
        throw StateError('最多保存 10 个阅读样式预设。');
      }
      if (records.any(
        (record) =>
            (record.value['name'] as String).toLowerCase() ==
            name.toLowerCase(),
      )) {
        throw const FormatException('已存在同名阅读样式预设。');
      }
      final now = DateTime.now().toUtc();
      var id = 'style-${now.microsecondsSinceEpoch.toRadixString(36)}';
      while (await _readerStylePresets.record(id).exists(transaction)) {
        id = '${id}_';
      }
      final preset = ReaderStylePreset(
        id: id,
        name: name,
        settings: settings,
        createdAt: now,
      );
      await _readerStylePresets.record(id).put(transaction, preset.toJson());
      return preset;
    });
  }

  Future<void> deleteReaderStylePreset(String id) =>
      _readerStylePresets.record(id).delete(database);

  Future<List<Bookmark>> bookmarks() async {
    final records = await _notes.find(
      database,
      finder: Finder(sortOrders: [SortOrder('createdAt', false)]),
    );
    return [
      for (final record in records)
        Bookmark.fromJson(Map<String, dynamic>.from(record.value)),
    ];
  }

  Future<void> saveBookmark(Bookmark bookmark, {Book? expectedBook}) async {
    final record = _notes.record(bookmark.id);
    if (bookmark.chapterId == null &&
        bookmark.paragraphFingerprint == null &&
        bookmark.sourceId == null) {
      // Positional bookmarks from older versions have no raw-text binding.
      await record.put(database, bookmark.toJson());
      return;
    }
    await database.transaction((transaction) async {
      final book = await _books.record(bookmark.bookId).get(transaction);
      if (book == null) throw StateError('书籍已移出书架，未保存助手笔记。');
      // Check the persisted slot, not the controller's pre-transaction view.
      // Read only this paragraph; a save need not materialize the entire book.
      final chapters = book['chapters'] as List? ?? const [];
      final ci = bookmark.chapterIndex;
      final chapter = ci >= 0 && ci < chapters.length
          ? chapters[ci] as Map?
          : null;
      final paragraphs = chapter?['paragraphs'] as List? ?? const [];
      final pi = bookmark.paragraphIndex;
      final raw = pi >= 0 && pi < paragraphs.length ? paragraphs[pi] : null;
      if ((expectedBook != null &&
              (expectedBook.id != bookmark.bookId ||
                  expectedBook.url != book['url'])) ||
          book['sourceId'] != bookmark.sourceId ||
          bookmark.chapterId == null ||
          chapter?['id'] != bookmark.chapterId ||
          raw is! String ||
          ReaderMark.fingerprint(raw) != bookmark.paragraphFingerprint ||
          bookmark.quote.isEmpty ||
          !ReaderMark.hasUniqueOccurrence(raw, bookmark.quote)) {
        throw StateError('书籍来源、章节或段落已变化，未保存助手笔记。');
      }
      await record.put(transaction, bookmark.toJson());
    });
  }

  Future<void> deleteBookmark(String id) async {
    await _notes.record(id).delete(database);
  }

  Future<List<ReaderMark>> readerMarks() async {
    final records = await _readerMarks.find(
      database,
      finder: Finder(sortOrders: [SortOrder('createdAt', false)]),
    );
    return [
      for (final record in records)
        ReaderMark.fromJson({
          'id': record.key,
          ...Map<String, dynamic>.from(record.value),
        }),
    ];
  }

  Future<ReaderMark> saveReaderMark(
    Book expectedBook,
    int chapterIndex,
    int paragraphIndex, {
    required ReaderMarkColor color,
    required String note,
    required String? selectedText,
    required String paragraphFingerprint,
  }) {
    ReaderMark.validateNote(note);
    final normalizedSelectedText = ReaderMark.validateSelectedText(
      selectedText,
    );
    if (paragraphFingerprint.isEmpty) {
      throw const FormatException('段落标注缺少原文校验信息。');
    }
    return database.transaction((transaction) async {
      final stored = await _books.record(expectedBook.id).get(transaction);
      if (stored == null) throw StateError('书籍已移出书架，未保存段落标注。');
      final book = Book.fromJson(Map<String, dynamic>.from(stored));
      if (book.sourceId != expectedBook.sourceId ||
          book.url != expectedBook.url ||
          chapterIndex < 0 ||
          chapterIndex >= book.chapters.length ||
          chapterIndex >= expectedBook.chapters.length ||
          book.chapters[chapterIndex].id !=
              expectedBook.chapters[chapterIndex].id ||
          paragraphIndex < 0 ||
          paragraphIndex >= book.chapters[chapterIndex].paragraphs.length ||
          paragraphIndex >=
              expectedBook.chapters[chapterIndex].paragraphs.length ||
          ReaderMark.fingerprint(
                book.chapters[chapterIndex].paragraphs[paragraphIndex],
              ) !=
              paragraphFingerprint) {
        throw StateError('书籍来源、章节或段落已变化，未保存段落标注。');
      }
      final paragraph = book.chapters[chapterIndex].paragraphs[paragraphIndex];
      if (normalizedSelectedText != null &&
          !ReaderMark.hasUniqueOccurrence(paragraph, normalizedSelectedText)) {
        throw const FormatException('选中文字已变化或在段落中不唯一。');
      }
      final records = await _readerMarks.find(
        transaction,
        finder: Finder(filter: Filter.equals('bookId', book.id)),
      );
      ReaderMark? existing;
      for (final record in records) {
        final mark = ReaderMark.fromJson({
          'id': record.key,
          ...Map<String, dynamic>.from(record.value),
        });
        if (mark.sourceId == book.sourceId &&
            mark.chapterId == book.chapters[chapterIndex].id &&
            mark.paragraphIndex == paragraphIndex &&
            mark.paragraphFingerprint == paragraphFingerprint) {
          if (mark.selectedText == normalizedSelectedText) {
            existing = mark;
            break;
          }
          if (normalizedSelectedText != null && mark.selectedText != null) {
            final selectedStart = paragraph.indexOf(normalizedSelectedText);
            final existingStart = paragraph.indexOf(mark.selectedText!);
            if (selectedStart < existingStart + mark.selectedText!.length &&
                existingStart < selectedStart + normalizedSelectedText.length) {
              throw const FormatException('选中文字不能与已有选区重叠。');
            }
          }
        }
      }
      final now = DateTime.now().toUtc();
      if (existing != null) {
        final updated = ReaderMark(
          id: existing.id,
          bookId: book.id,
          sourceId: book.sourceId,
          chapterId: book.chapters[chapterIndex].id,
          paragraphIndex: paragraphIndex,
          paragraphFingerprint: paragraphFingerprint,
          color: color,
          note: note,
          selectedText: normalizedSelectedText,
          createdAt: existing.createdAt,
        );
        await _readerMarks
            .record(updated.id)
            .put(transaction, updated.toJson());
        return updated;
      }
      if (records.length >= ReaderMark.maxPerBook) {
        throw StateError('每本书最多保存 ${ReaderMark.maxPerBook} 条段落标注。');
      }
      var id = 'mark-${now.microsecondsSinceEpoch.toRadixString(36)}';
      while (await _readerMarks.record(id).exists(transaction)) {
        id = '${id}_';
      }
      final mark = ReaderMark(
        id: id,
        bookId: book.id,
        sourceId: book.sourceId,
        chapterId: book.chapters[chapterIndex].id,
        paragraphIndex: paragraphIndex,
        paragraphFingerprint: paragraphFingerprint,
        color: color,
        note: note,
        selectedText: normalizedSelectedText,
        createdAt: now,
      );
      await _readerMarks.record(id).put(transaction, mark.toJson());
      return mark;
    });
  }

  Future<void> deleteReaderMark(String id) =>
      _readerMarks.record(id).delete(database);

  Future<List<ReadingActivity>> readingActivities() async {
    final records = await _readingActivity.find(
      database,
      finder: Finder(sortOrders: [SortOrder('occurredAt', false)]),
    );
    return [
      for (final record in records)
        ReadingActivity.fromJson(Map<String, dynamic>.from(record.value)),
    ];
  }

  Future<ReadingActivity> recordReadingActivity(
    Book expectedBook,
    int chapterIndex,
    ReadingActivityKind kind,
  ) => database.transaction((transaction) async {
    final stored = await _books.record(expectedBook.id).get(transaction);
    if (stored == null) throw StateError('书籍已移出书架，未记录阅读足迹。');
    final book = Book.fromJson(Map<String, dynamic>.from(stored));
    if (book.sourceId != expectedBook.sourceId ||
        book.url != expectedBook.url ||
        chapterIndex < 0 ||
        chapterIndex >= book.chapters.length ||
        chapterIndex >= expectedBook.chapters.length ||
        book.chapters[chapterIndex].id !=
            expectedBook.chapters[chapterIndex].id) {
      throw StateError('书籍来源或章节已变化，未记录阅读足迹。');
    }
    final recent = await _readingActivity.find(
      transaction,
      finder: Finder(
        filter: Filter.equals('bookId', book.id),
        sortOrders: [SortOrder('occurredAt', false)],
        limit: 1,
      ),
    );
    final now = DateTime.now().toUtc();
    if (recent.isNotEmpty) {
      final previous = ReadingActivity.fromJson(
        Map<String, dynamic>.from(recent.first.value),
      );
      final age = now.difference(previous.occurredAt.toUtc());
      if (previous.chapterIndex == chapterIndex &&
          previous.kind == kind &&
          !age.isNegative &&
          age <= ReadingActivity.dedupeWindow) {
        return previous;
      }
    }
    var id = 'activity-${now.microsecondsSinceEpoch.toRadixString(36)}';
    while (await _readingActivity.record(id).exists(transaction)) {
      id = '${id}_';
    }
    final activity = ReadingActivity(
      id: id,
      bookId: book.id,
      bookTitle: book.title,
      author: book.author,
      sourceId: book.sourceId,
      chapterIndex: chapterIndex,
      chapterId: book.chapters[chapterIndex].id,
      chapterTitle: book.chapters[chapterIndex].title,
      kind: kind,
      occurredAt: now,
    );
    await _readingActivity.record(id).put(transaction, activity.toJson());
    final all = await _readingActivity.find(
      transaction,
      finder: Finder(sortOrders: [SortOrder('occurredAt', false)]),
    );
    for (final record in all.skip(ReadingActivity.maxEntries)) {
      await _readingActivity.record(record.key).delete(transaction);
    }
    return activity;
  });

  Future<void> clearReadingActivities() => _readingActivity.delete(database);

  Future<Uint8List> exportLocalBackup() async {
    final backup = await database.transaction((transaction) async {
      final localBooks = <Book>[];
      for (final record in await _books.find(transaction)) {
        final book = Book.fromJson(Map<String, dynamic>.from(record.value));
        if (!book.isRemote) localBooks.add(book);
      }
      final localIds = {for (final book in localBooks) book.id};
      final notes = <Bookmark>[
        for (final record in await _notes.find(transaction))
          if (localIds.contains(record.value['bookId']))
            Bookmark.fromJson(Map<String, dynamic>.from(record.value)),
      ];
      final groups = <ShelfGroup>[
        for (final record in await _shelfGroups.find(transaction))
          ShelfGroup(
            id: record.key,
            name: record.value['name'] as String,
            createdAt: DateTime.parse(record.value['createdAt'] as String),
            bookIds: (record.value['bookIds'] as List? ?? const [])
                .cast<String>()
                .where(localIds.contains),
          ),
      ];
      final textRules = <String, List<BookTextRule>>{
        for (final record in await _textRules.find(transaction))
          if (localIds.contains(record.key))
            record.key: _decodeTextRules(record.value),
      };
      final settings = ReaderSettings.fromJson(
        Map<String, dynamic>.from(
          await _meta.record('settings').get(transaction) ?? {},
        ),
      );
      return LocalBackup(
        createdAt: DateTime.now().toUtc(),
        books: localBooks,
        bookmarks: notes,
        groups: groups,
        textRules: textRules,
        settings: settings,
      );
    });
    final bytes = LocalBackupCodec.encode(backup);
    LocalBackupCodec.decode(bytes);
    return bytes;
  }

  Future<Uint8List> exportEncryptedLocalBackup(String password) async =>
      EncryptedLocalBackupCodec.encrypt(await exportLocalBackup(), password);

  Future<LocalBackupPlan> prepareLocalBackup(Uint8List bytes) async {
    final backup = LocalBackupCodec.decode(bytes);
    final existingIds = {
      for (final record in await _books.find(database)) record.key,
    };
    return LocalBackupPlan(backup: backup, existingBookIds: existingIds);
  }

  Future<LocalBackupPlan> prepareEncryptedLocalBackup(
    Uint8List bytes,
    String password,
  ) async => prepareLocalBackup(
    await EncryptedLocalBackupCodec.decrypt(bytes, password),
  );

  Future<LocalBackupImportResult> restoreLocalBackup(
    LocalBackupPlan plan, {
    bool restoreSettings = false,
  }) async {
    final backup = LocalBackupCodec.decode(
      LocalBackupCodec.encode(plan.backup),
    );
    return database.transaction((transaction) async {
      final existingIds = {
        for (final record in await _books.find(transaction)) record.key,
      };
      if (existingIds.length != plan.existingBookIds.length ||
          !existingIds.containsAll(plan.existingBookIds)) {
        throw StateError('书架在预览后已变化，请重新预览备份。');
      }
      final imported = {
        for (final book in backup.books)
          if (!existingIds.contains(book.id)) book.id,
      };
      for (final book in backup.books) {
        if (imported.contains(book.id)) {
          await _books.record(book.id).put(transaction, book.toJson());
        }
      }

      var importedBookmarks = 0;
      for (final note in backup.bookmarks) {
        if (!imported.contains(note.bookId)) continue;
        var id = note.id;
        if (await _notes.record(id).exists(transaction)) {
          var suffix = 0;
          do {
            id =
                'restored-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${suffix++}';
          } while (await _notes.record(id).exists(transaction));
        }
        await _notes
            .record(id)
            .put(
              transaction,
              Bookmark(
                id: id,
                bookId: note.bookId,
                chapterIndex: note.chapterIndex,
                paragraphIndex: note.paragraphIndex,
                quote: note.quote,
                sourceId: note.sourceId,
                chapterId: note.chapterId,
                paragraphFingerprint: note.paragraphFingerprint,
                note: note.note,
                createdAt: note.createdAt,
              ).toJson(),
            );
        importedBookmarks++;
      }

      final currentGroups = <ShelfGroup>[
        for (final record in await _shelfGroups.find(transaction))
          ShelfGroup.fromJson(
            record.key,
            Map<String, dynamic>.from(record.value),
          ),
      ];
      var newGroups = 0;
      var mergedGroups = 0;
      for (final group in backup.groups) {
        final members = group.bookIds.where(imported.contains).toSet();
        final match = currentGroups.indexWhere(
          (stored) => stored.name.toLowerCase() == group.name.toLowerCase(),
        );
        if (match >= 0) {
          final existing = currentGroups[match];
          final merged = {...existing.bookIds, ...members};
          if (merged.length == existing.bookIds.length) continue;
          await _shelfGroups.record(existing.id).update(transaction, {
            'bookIds': merged.toList(),
          });
          currentGroups[match] = ShelfGroup(
            id: existing.id,
            name: existing.name,
            createdAt: existing.createdAt,
            bookIds: merged,
          );
          mergedGroups++;
        } else {
          if (currentGroups.length >= 32) {
            throw StateError('书架分组已满，未恢复任何备份内容。');
          }
          var id = group.id;
          if (currentGroups.any((stored) => stored.id == id)) {
            id =
                'group-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${currentGroups.length}';
            while (currentGroups.any((stored) => stored.id == id)) {
              id = '${id}_';
            }
          }
          final created = ShelfGroup(
            id: id,
            name: group.name,
            createdAt: group.createdAt,
            bookIds: members,
          );
          await _shelfGroups.record(id).put(transaction, created.toJson());
          currentGroups.add(created);
          newGroups++;
        }
      }

      var importedRules = 0;
      for (final entry in backup.textRules.entries) {
        if (!imported.contains(entry.key) || entry.value.isEmpty) continue;
        final record = _textRules.record(entry.key);
        if (await record.exists(transaction)) {
          throw StateError('替换规则与本地记录冲突，未恢复任何备份内容。');
        }
        await record.put(transaction, {
          'rules': [for (final rule in entry.value) rule.toJson()],
        });
        importedRules += entry.value.length;
      }
      if (restoreSettings) {
        await _meta
            .record('settings')
            .put(
              transaction,
              backup.settings.toJson(localPreferences: false),
              merge: true,
            );
      }
      return LocalBackupImportResult(
        importedBooks: imported.length,
        skippedBooks: backup.books.length - imported.length,
        importedBookmarks: importedBookmarks,
        newGroups: newGroups,
        mergedGroups: mergedGroups,
        importedRules: importedRules,
        settingsRestored: restoreSettings,
      );
    });
  }

  /// 所有书源，按 `customOrder` 从小到大排列。
  ///
  /// 排序在 Dart 侧完成而不是交给 sembast 的 [SortOrder]：导入的原始 JSON 常常
  /// 没有 `customOrder` 这个键，sembast 会把缺字段的记录当成最小/最大之外的值，
  /// 于是「置顶」写进去的负数反而排到最后。这里统一按 legado 的语义——缺字段就是
  /// 0——并在值相同时保留 `sources` 的原始顺序（Dart 的 [List.sort] 不稳定，
  /// 所以显式带上索引）。
  Future<List<BookSource>> sources() => _orderedSources(database);

  Future<List<BookSource>> _orderedSources(DatabaseClient client) async {
    final records = await _sources.find(client);
    final order = <String, int>{
      for (final record in records)
        record.key: _customOrder(record.value['customOrder']),
    };
    final sorted = records.toList();
    final index = <String, int>{
      for (var i = 0; i < sorted.length; i++) sorted[i].key: i,
    };
    sorted.sort((a, b) {
      final byOrder = order[a.key]!.compareTo(order[b.key]!);
      return byOrder != 0 ? byOrder : index[a.key]!.compareTo(index[b.key]!);
    });
    return [
      for (final record in sorted)
        BookSource(Map<String, dynamic>.from(record.value)),
    ];
  }

  Future<void> saveSources(List<BookSource> sources) async {
    await database.transaction((transaction) async {
      for (final source in sources) {
        await _sources.record(source.id).put(transaction, source.toJson());
      }
    });
  }

  Future<List<RssSourceDefinition>> rssSources() async {
    final records = await _rssSources.find(
      database,
      finder: Finder(
        sortOrders: [SortOrder('customOrder'), SortOrder(Field.key)],
        limit: RssSourceImporter.maxDefinitions,
      ),
    );
    return List.unmodifiable(
      records.map((record) => RssSourceDefinition.fromJson(record.value)),
    );
  }

  /// Upserts the chosen local entries by feed URL; no subscriptions are fetched.
  Future<int> saveRssSources(List<RssSourceDefinition> sources) async {
    RssSourceImporter.validateCount(sources.length);
    if (sources.isEmpty) return 0;
    final incoming = {for (final source in sources) source.sourceUrl: source};
    return database.transaction((transaction) async {
      final keys = await _rssSources.findKeys(transaction);
      RssSourceImporter.validateCount({...keys, ...incoming.keys}.length);
      for (final entry in incoming.entries) {
        await _rssSources
            .record(entry.key)
            .put(transaction, entry.value.toJson());
      }
      return incoming.length;
    });
  }

  static const _sourceSubscriptionsKey = 'source_subscriptions';

  Future<List<SourceSubscription>> sourceSubscriptions() =>
      _readSourceSubscriptions(database);

  Future<List<SourceSubscription>> _readSourceSubscriptions(
    DatabaseClient client,
  ) async {
    final stored = await _meta.record(_sourceSubscriptionsKey).get(client);
    return stored == null
        ? const []
        : SourceSubscriptionImporter.decodeList(stored['definitions']);
  }

  /// Restores definitions by their original ID and orders them by customOrder.
  Future<List<SourceSubscription>> importSourceSubscriptions(
    List<SourceSubscription> definitions,
  ) {
    SourceSubscriptionImporter.validateCount(definitions.length);
    final incoming = List<SourceSubscription>.of(definitions, growable: false);
    return database.transaction((transaction) async {
      final saved = await _readSourceSubscriptions(transaction);
      if (incoming.isEmpty) return saved;
      final byId = {
        for (final definition in saved) definition.id: definition,
        for (final definition in incoming) definition.id: definition,
      };
      SourceSubscriptionImporter.validateCount(byId.length);
      return _writeSourceSubscriptions(
        transaction,
        _orderedSourceSubscriptions(byId.values),
      );
    });
  }

  /// Appends an independently validated subscription definition locally.
  /// Checking duplicates and allocating its identity happen in one transaction.
  Future<List<SourceSubscription>> addSourceSubscription({
    required String name,
    required String url,
    required int type,
  }) => database.transaction((transaction) async {
    final saved = await _readSourceSubscriptions(transaction);
    SourceSubscriptionImporter.validateCount(saved.length + 1);

    final occupiedIds = saved.map((definition) => definition.id).toSet();
    var id = DateTime.now().microsecondsSinceEpoch;
    while (occupiedIds.contains(id)) {
      id++;
    }
    final lastOrder = saved.isEmpty ? 0 : saved.last.customOrder;
    // A tie at the imported integer limit keeps the new entry last.
    final order = lastOrder == SourceSubscription.maxCustomOrder
        ? lastOrder
        : lastOrder + 1;
    final definition = SourceSubscription.local(
      id: id,
      name: name,
      url: url,
      type: type,
      customOrder: order,
    );
    _requireAvailableSubscriptionUrl(saved, definition.url);
    return _writeSourceSubscriptions(transaction, [...saved, definition]);
  });

  /// Updates the editor fields without changing identity, order or update
  /// metadata. A definition removed since the editor opened is not recreated.
  Future<List<SourceSubscription>> editSourceSubscription(
    int id, {
    required String name,
    required String url,
    required int type,
  }) => database.transaction((transaction) async {
    final saved = await _readSourceSubscriptions(transaction);
    final index = saved.indexWhere((definition) => definition.id == id);
    if (index < 0) throw StateError('这条订阅定义已不存在。');
    final edited = saved[index].copyWith(name: name, url: url, type: type);
    _requireAvailableSubscriptionUrl(saved, edited.url, exceptId: id);

    final updated = saved.toList();
    updated[index] = edited;
    return _writeSourceSubscriptions(transaction, updated);
  });

  /// Removes only subscription definitions, leaving previously imported
  /// sources and rules intact.
  Future<List<SourceSubscription>> deleteSourceSubscriptions(
    Iterable<int> ids,
  ) {
    final selected = ids.toSet();
    return database.transaction((transaction) async {
      final saved = await _readSourceSubscriptions(transaction);
      final retained = saved
          .where((definition) => !selected.contains(definition.id))
          .toList();
      if (retained.length == saved.length) return saved;
      return _writeSourceSubscriptions(transaction, retained);
    });
  }

  /// Renumbers definitions from one, preserving their current relative order.
  Future<List<SourceSubscription>> resetSourceSubscriptionOrder() =>
      database.transaction((transaction) async {
        final saved = await _readSourceSubscriptions(transaction);
        final ordered = _orderedSourceSubscriptions(saved);
        return _writeSourceSubscriptions(transaction, [
          for (final (index, definition) in ordered.indexed)
            definition.copyWith(customOrder: index + 1),
        ]);
      });

  Future<List<SourceSubscription>> _writeSourceSubscriptions(
    DatabaseClient client,
    Iterable<SourceSubscription> definitions,
  ) async {
    final saved = List<SourceSubscription>.unmodifiable(definitions);
    await _meta.record(_sourceSubscriptionsKey).put(client, {
      'definitions': [for (final definition in saved) definition.toJson()],
    });
    return saved;
  }

  static Iterable<SourceSubscription> _orderedSourceSubscriptions(
    Iterable<SourceSubscription> definitions,
  ) {
    final ranked = definitions.indexed.toList()
      ..sort((left, right) {
        final order = left.$2.customOrder.compareTo(right.$2.customOrder);
        return order == 0 ? left.$1.compareTo(right.$1) : order;
      });
    return ranked.map((entry) => entry.$2);
  }

  static void _requireAvailableSubscriptionUrl(
    List<SourceSubscription> saved,
    String url, {
    int? exceptId,
  }) {
    final uri = _publicSourceSubscriptionUri(url);
    if (uri == null || uri.userInfo.isNotEmpty) {
      throw const FormatException('订阅地址必须是无账号密码的公开 HTTP(S) URL。');
    }
    final key = _sourceSubscriptionUrlKey(uri);
    for (final definition in saved) {
      if (definition.id == exceptId) continue;
      final existing = _publicSourceSubscriptionUri(definition.url);
      if (existing != null && _sourceSubscriptionUrlKey(existing) == key) {
        throw const FormatException('此订阅地址已存在。');
      }
    }
  }

  static Uri? _publicSourceSubscriptionUri(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    final host = uri.host.endsWith('.')
        ? uri.host.substring(0, uri.host.length - 1)
        : uri.host;
    if (host.isEmpty || NetworkAddressPolicy.isForbiddenHost(host)) return null;
    return uri;
  }

  static Uri _sourceSubscriptionUrlKey(Uri uri) => uri
      .replace(userInfo: '', path: uri.path.isEmpty ? '/' : null)
      .removeFragment();

  Future<SourceImportCommitResult> commitSourceImport(
    SourceImportPreview preview, {
    Set<String>? selectedSourceIds,
  }) async {
    final selected =
        selectedSourceIds ?? {for (final source in preview.sources) source.id};
    var added = 0;
    var updated = 0;
    var unchanged = 0;
    final committed = <String>[];
    await database.transaction((transaction) async {
      for (final source in preview.sources) {
        if (!selected.contains(source.id)) continue;
        final record = _sources.record(source.id);
        final existing = await record.get(transaction);
        final json = source.toJson();
        if (existing == null) {
          added++;
        } else if (_storedSourceIsCurrent(existing, source.lastUpdateTime)) {
          // A re-import of the same or an older file must not wipe local
          // order, health tags, or edits. Missing timestamps still update.
          unchanged++;
          continue;
        } else {
          updated++;
          final localEnabled = existing['enabled'];
          if (localEnabled is bool) json['enabled'] = localEnabled;
          final localExplore = existing['enabledExplore'];
          if (localExplore is bool || localExplore == 0 || localExplore == 1) {
            json['enabledExplore'] = localExplore;
          }
          // Manual order and the last measured response belong to this
          // install, not to the file being imported.
          for (final key in ['customOrder', 'respondTime']) {
            if (existing.containsKey(key)) json[key] = existing[key];
          }
        }
        await record.put(transaction, json);
        await _sourceStates
            .record(source.id)
            .put(
              transaction,
              SourceImportState(
                sourceId: source.id,
                kind: preview.provenance.kind,
                label: preview.provenance.label,
                requestedUri: preview.provenance.requestedUri,
                finalUri: preview.provenance.finalUri,
                responseBytes: preview.provenance.responseBytes,
                contentType: preview.provenance.contentType,
              ).toJson(),
            );
        committed.add(source.id);
      }
    });
    return SourceImportCommitResult(
      added: added,
      updated: updated,
      unchanged: unchanged,
      sourceIds: committed,
    );
  }

  /// True when both sides have a clock and the stored source is not older.
  static bool _storedSourceIsCurrent(
    Map<String, Object?> existing,
    int incoming,
  ) {
    if (incoming <= 0) return false;
    final stored = existing['lastUpdateTime'];
    final storedTime = stored is num
        ? stored.toInt()
        : stored is String
        ? int.tryParse(stored.trim()) ?? 0
        : 0;
    return storedTime > 0 && incoming <= storedTime;
  }

  Future<SourceImportState?> sourceState(String id) async {
    final json = await _sourceStates.record(id).get(database);
    return json == null
        ? null
        : SourceImportState.fromJson(Map<String, dynamic>.from(json));
  }

  Future<void> saveSource(BookSource source) => saveSources([source]);

  Future<void> setSourceEnabled(String id, bool enabled) async {
    await _sources.record(id).update(database, {'enabled': enabled});
  }

  /// Toggles a source's participation in the discover page without touching
  /// [BookSource.enabled], which governs search and 换源.
  Future<void> setSourceEnabledExplore(String id, bool enabledExplore) async {
    await _sources.record(id).update(database, {
      'enabledExplore': enabledExplore,
    });
  }

  /// Moves [id] above every other source by taking the current minimum order and
  /// subtracting one, matching legado's `topSource`.
  ///
  /// Returns the saved source, or null when the id is not installed.
  Future<BookSource?> moveSourceToTop(String id) async {
    BookSource? target;
    int? minOrder;
    for (final record in await _sources.find(database)) {
      final order = _customOrder(record.value['customOrder']);
      if (record.key == id) {
        target = BookSource(Map<String, dynamic>.from(record.value));
        continue;
      }
      if (minOrder == null || order < minOrder) minOrder = order;
    }
    final resolved = target;
    if (resolved == null) return null;
    // First source installed: keep legado's 0 baseline instead of going negative.
    final next = resolved.withCustomOrder((minOrder ?? 0) - 1);
    await saveSource(next);
    return next;
  }

  /// Moves [id] below every other source by taking the current maximum order and
  /// adding one, matching legado's `bottomSource`.
  ///
  /// Returns the saved source, or null when the id is not installed.
  Future<BookSource?> moveSourceToBottom(String id) async {
    BookSource? target;
    int? maxOrder;
    for (final record in await _sources.find(database)) {
      final order = _customOrder(record.value['customOrder']);
      if (record.key == id) {
        target = BookSource(Map<String, dynamic>.from(record.value));
        continue;
      }
      if (maxOrder == null || order > maxOrder) maxOrder = order;
    }
    final resolved = target;
    if (resolved == null) return null;
    final next = resolved.withCustomOrder((maxOrder ?? 0) + 1);
    await saveSource(next);
    return next;
  }

  /// Moves [id] one step in the manual order.
  ///
  /// [steps] is `-1` to move up or `1` to move down. Equal `customOrder` values
  /// are rewritten to `0..n-1` first, so one step stays one step instead of
  /// jumping over every tied source. Returns null when the id is missing or
  /// already at that end.
  Future<BookSource?> moveSource(String id, {required int steps}) async {
    if (steps != -1 && steps != 1) {
      throw ArgumentError.value(steps, 'steps', '只能是 -1 或 1。');
    }
    final ordered = await sources();
    final index = ordered.indexWhere((source) => source.id == id);
    if (index < 0) return null;
    final target = index + steps;
    if (target < 0 || target >= ordered.length) return null;
    final next = [...ordered];
    final moved = next.removeAt(index);
    next.insert(target, moved);
    final updated = <BookSource>[];
    final changed = <BookSource>[];
    for (var i = 0; i < next.length; i++) {
      final source = next[i].customOrder == i
          ? next[i]
          : next[i].withCustomOrder(i);
      updated.add(source);
      if (!identical(source, next[i])) changed.add(source);
    }
    if (changed.isNotEmpty) await saveSources(changed);
    return updated[target];
  }

  /// Moves a row relative to another installed source, changing only order.
  /// The latest source definitions and order are read inside the transaction.
  Future<bool> moveSourceRelative(
    String id,
    String anchorId, {
    required bool after,
  }) => database.transaction((transaction) async {
    if (id == anchorId) return false;
    final ordered = await _orderedSources(transaction);
    final index = ordered.indexWhere((source) => source.id == id);
    final anchor = ordered.indexWhere((source) => source.id == anchorId);
    if (index < 0 || anchor < 0) throw StateError('书源列表已变化，请重新拖拽。');
    final target = anchor - (index < anchor ? 1 : 0) + (after ? 1 : 0);
    if (index == target) return false;
    ordered.insert(target, ordered.removeAt(index));
    for (final (order, source) in ordered.indexed) {
      if (source.customOrder == order) continue;
      await _sources.record(source.id).update(transaction, {
        'customOrder': order,
      });
    }
    return true;
  });

  static int _customOrder(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  /// Replaces one source record wholesale after an edit.
  ///
  /// The record key is the source URL and the URL is the primary key in legado
  /// too, so an edit that changes it must delete the old record; callers that
  /// only change editable fields can rely on this method instead.
  Future<void> replaceSource(BookSource source) async {
    await _sources.record(source.id).put(database, source.toJson());
  }

  /// Removes several sources in one transaction.
  Future<void> deleteSources(Iterable<String> ids) async {
    for (final id in ids) {
      await deleteSource(id);
    }
  }

  /// Stored discover form values for one source, keyed by kind title.
  Future<Map<String, String>> exploreInfo(String sourceId) async {
    final json = await _sourceExploreInfo.record(sourceId).get(database);
    if (json == null) return {};
    return {
      for (final entry in json.entries)
        if (entry.value is String) entry.key: entry.value as String,
    };
  }

  Future<void> saveExploreInfo(
    String sourceId,
    Map<String, String> values,
  ) async {
    if (values.isEmpty) {
      await _sourceExploreInfo.record(sourceId).delete(database);
      return;
    }
    await _sourceExploreInfo.record(sourceId).put(database, values);
  }

  /// Last discover source and category per source, mirroring legado's
  /// `exploreMainSourceUrl` + `exploreMainKind` preferences.
  Future<ExploreMainSelection> exploreSelection() async {
    final json = await _meta.record('explore_selection').get(database);
    return ExploreMainSelection(
      sourceUrl: json?['sourceUrl'] is String
          ? json!['sourceUrl'] as String
          : null,
      kindKeyBySource: {
        if (json?['kindKeyBySource'] is Map)
          for (final entry in (json!['kindKeyBySource'] as Map).entries)
            if (entry.value is String)
              entry.key.toString(): entry.value as String,
      },
      showContent: json?['showContent'] == true,
    );
  }

  Future<void> saveExploreSelection(ExploreMainSelection selection) async {
    await _meta.record('explore_selection').put(database, {
      if (selection.sourceUrl != null) 'sourceUrl': selection.sourceUrl,
      'kindKeyBySource': selection.kindKeyBySource,
      'showContent': selection.showContent,
    });
  }

  /// Recent search keywords, newest first, capped at [maxSearchHistory].
  ///
  /// Legado keeps the same list in `searchHistory` preferences. It is small,
  /// purely local and cheap to rewrite, so a single meta record is enough —
  /// no separate store and no index.
  static const maxSearchHistory = 12;

  Future<List<String>> searchHistory() async {
    final json = await _meta.record('search_history').get(database);
    final entries = json?['entries'];
    if (entries is! List) return const [];
    return [
      for (final entry in entries)
        if (entry is String && entry.trim().isNotEmpty) entry,
    ];
  }

  Future<List<String>> rememberSearch(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return searchHistory();
    final current = await searchHistory();
    final next = <String>[
      trimmed,
      for (final item in current)
        if (item != trimmed) item,
    ];
    final capped = next.take(maxSearchHistory).toList();
    await _meta.record('search_history').put(database, {'entries': capped});
    return capped;
  }

  Future<void> clearSearchHistory() async {
    await _meta.record('search_history').delete(database);
  }

  Future<void> deleteSource(String id) async {
    await database.transaction((transaction) async {
      await _sources.record(id).delete(transaction);
      await _sourceStates.record(id).delete(transaction);
      for (final record in await _sourceSwitchCandidateCaches.find(
        transaction,
      )) {
        SourceCandidateCache cache;
        try {
          cache = SourceCandidateCache.fromJson(
            Map<String, dynamic>.from(record.value),
          );
        } on FormatException {
          await _sourceSwitchCandidateCaches
              .record(record.key)
              .delete(transaction);
          continue;
        } on TypeError {
          await _sourceSwitchCandidateCaches
              .record(record.key)
              .delete(transaction);
          continue;
        }
        // The snapshot itself is book-scoped, so deleting the source that
        // originally produced it must not discard candidates from sources that
        // are still installed. Only its own entries are pruned below.
        final retained = cache.entries
            .where((entry) => entry.candidate.sourceId != id)
            .toList();
        if (retained.length == cache.entries.length) continue;
        final target = _sourceSwitchCandidateCaches.record(record.key);
        if (retained.isEmpty) {
          await target.delete(transaction);
        } else {
          await target.put(
            transaction,
            cache.copyWith(entries: retained).toJson(),
          );
        }
      }
    });
  }
}
