import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/domain/book.dart';
import 'package:read_pilot/services/book_text_rules.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late AppController controller;

  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'text-rules-${DateTime.now().microsecondsSinceEpoch}',
    );
    controller = AppController(AppRepository(database), SourceEngine());
    await controller.initialize();
  });

  tearDown(() async {
    controller.dispose();
    await database.close();
  });

  test('replacements are literal, ordered, and never mutate their input', () {
    final rules = [
      const BookTextRule(id: 'first', needle: '[a-z]', replacement: '词'),
      const BookTextRule(id: 'second', needle: '词', replacement: '新词'),
      const BookTextRule(
        id: 'disabled',
        needle: '新词',
        replacement: '不出现',
        enabled: false,
      ),
    ];
    const raw = '原文 [a-z] 完。';
    expect(BookTextRules.apply(raw, rules), '原文 新词 完。');
    expect(raw, '原文 [a-z] 完。');
    expect(BookTextRules.apply(raw, rules.reversed), '原文 词 完。');
  });

  test('imported regex titles apply captures and persist their mode', () {
    final rule = GlobalTextRule.fromJson({
      'id': 'title-regex',
      'needle': r'^第([0-9]+)章',
      'replacement': r'第$1节',
      'isRegex': true,
      'scopeTitle': true,
      'scopeContent': false,
    });

    expect(BookTextRules.apply('第12章 开篇', [rule]), '第12节 开篇');
    expect(rule.toJson()['isRegex'], isTrue);
    expect(BookTextRules.apply('第一章 开篇', [rule]), '第一章 开篇');
  });

  test('saved display regex rules reject complex repetitions', () {
    for (final pattern in [
      r'(a+)+',
      r'^a{1,100}b',
      r'a+z',
      r'(?=前)前',
      '[a&&z]',
    ]) {
      expect(
        () => GlobalTextRule.fromJson({
          'id': 'unsafe',
          'needle': pattern,
          'replacement': '',
          'isRegex': true,
        }),
        throwsFormatException,
        reason: pattern,
      );
    }
  });

  test('regex display skips over-budget input, matches, and output', () {
    final anchored = GlobalTextRule(
      id: 'anchored',
      needle: r'^(甲+)',
      replacement: r'$1$1',
      isRegex: true,
    );
    final large = '甲' * 4097;
    expect(BookTextRules.apply(large, [anchored]), large);
    expect(BookTextRules.apply('甲甲甲', [anchored], outputLimit: 5), '甲甲甲');

    final perMatch = GlobalTextRule(
      id: 'matches',
      needle: '[甲]',
      replacement: '乙',
      isRegex: true,
    );
    final dense = '甲' * (BookTextRules.maxMatchesPerRule + 1);
    expect(BookTextRules.apply(dense, [perMatch]), dense);
    expect(BookTextRules.apply('甲甲', [perMatch]), '乙乙');
  });

  test('validation rejects newlines and very large or empty patterns', () {
    for (final input in [
      '',
      '   ',
      'a\n',
      String.fromCharCodes([97, 0x2028]),
      'x' * 65,
    ]) {
      expect(() => BookTextRules.validate(input, '替换'), throwsFormatException);
    }
    for (final value in ['a\r', 'x' * 129]) {
      expect(() => BookTextRules.validate('a', value), throwsFormatException);
    }
    expect(() => BookTextRules.validate('a', ''), returnsNormally);
  });

  test('display transform skips paragraphs and rules beyond its budget', () {
    final big = 'a' * (BookTextRules.maxOutputCharacters + 1);
    const rule = BookTextRule(id: 'a', needle: 'a', replacement: 'x');
    expect(BookTextRules.apply(big, [rule]), big);
    final dense = 'a' * (BookTextRules.maxMatchesPerRule + 1);
    expect(BookTextRules.apply(dense, [rule]), dense);
    expect(BookTextRules.apply('a' * 3, [rule]), 'xxx');
  });

  test('global rules leave room for a full set of per-book rules', () {
    final rules = [
      const BookTextRule(id: 'global', needle: '起点', replacement: '第0步'),
      for (var i = 0; i < 10; i++)
        BookTextRule(id: 'local-$i', needle: '第$i步', replacement: '第${i + 1}步'),
    ];
    expect(BookTextRules.applyChapter(['起点'], rules), ['第10步']);
  });

  test('chapter-wide expansion stays bounded and never partially replaces', () {
    const simple = BookTextRule(id: 'simple', needle: 'a', replacement: 'x');
    expect(BookTextRules.applyChapter(['a', 'b'], [simple]), ['x', 'b']);

    final raw = List<String>.filled(17, 'a' * 1024);
    final expansion = BookTextRule(
      id: 'expand',
      needle: 'a',
      replacement: 'x' * 128,
    );
    expect(BookTextRules.applyChapter(raw, [expansion]), same(raw));
  });

  test(
    'per-book rules persist without rewriting cached chapter text',
    () async {
      final book = controller.books.first;
      final original = book.chapters.first.paragraphs.first;
      final rule = await controller.addTextRule(book.id, '余生', '我生');
      expect(controller.textRules(book.id).single.id, rule.id);
      expect(
        controller.displayParagraph(book.id, original),
        original.replaceAll('余生', '我生'),
      );
      expect(
        controller.book(book.id)!.chapters.first.paragraphs.first,
        original,
      );

      final fresh = AppController(AppRepository(database), SourceEngine());
      addTearDown(fresh.dispose);
      await fresh.initialize();
      expect(fresh.textRules(book.id).single.needle, '余生');
      expect(fresh.book(book.id)!.chapters.first.paragraphs.first, original);
      expect(
        fresh.displayParagraph(book.id, original),
        original.replaceAll('余生', '我生'),
      );
    },
  );

  test(
    'global scope matches books and sources with exclusions taking priority',
    () async {
      final current = controller.books.first;
      final unrelated = controller.books.last;
      const origin = 'https://scope.example';
      Future<Book> addRemote(String id, String title) => controller.addBook(
        Book.fromJson({
          ...current.toJson(),
          'id': id,
          'title': title,
          'sourceId': origin,
          'url': '$origin/$id',
        }),
      );
      final included = await addRemote('include', '站内书');
      final excluded = await addRemote('exclude', '不净化');
      final revision = controller.textRulesRevision(current.id);
      await controller.saveGlobalTextRule(
        needle: '旧词',
        replacement: '中间词',
        scope: '${current.title}，$origin',
        scopeExclude: excluded.title,
        group: '字词清理',
      );
      await controller.addTextRule(current.id, '中间词', '本书词');

      expect(controller.displayParagraph(current.id, '旧词'), '本书词');
      expect(controller.displayParagraph(included.id, '旧词'), '中间词');
      expect(controller.displayParagraph(excluded.id, '旧词'), '旧词');
      expect(controller.displayParagraph(unrelated.id, '旧词'), '旧词');
      expect(controller.textRulesRevision(current.id), greaterThan(revision));
      expect(
        (await controller.repository.books())
            .firstWhere((item) => item.id == current.id)
            .chapters
            .first
            .paragraphs,
        current.chapters.first.paragraphs,
      );

      final reopened = AppController(AppRepository(database), SourceEngine());
      addTearDown(reopened.dispose);
      await reopened.initialize();
      expect(reopened.globalTextRules.single.group, '字词清理');
      expect(reopened.displayParagraph(included.id, '旧词'), '中间词');
      expect(reopened.displayParagraph(excluded.id, '旧词'), '旧词');
      await reopened.updateSettings(
        reopened.settings.copyWith(cleanText: false),
      );
      expect(reopened.displayParagraph(current.id, '旧词'), '旧词');
      expect(reopened.displayParagraph(included.id, '旧词'), '旧词');
    },
  );

  test(
    'global changes keep order, enable state and scope fragments bounded',
    () async {
      await expectLater(
        controller.saveGlobalTextRule(
          needle: '甲',
          replacement: '乙',
          scope: ',，;',
        ),
        throwsFormatException,
      );
      expect(controller.globalTextRules, isEmpty);
      expect(await controller.repository.globalTextRules(), isEmpty);
      await controller.saveGlobalTextRule(needle: '甲', replacement: '乙');
      await controller.saveGlobalTextRule(needle: '乙', replacement: '丙');
      final later = controller.globalTextRules.last;
      final book = controller.books.first;
      expect(controller.displayParagraph(book.id, '甲'), '丙');
      await controller.moveGlobalTextRule(later.id, -1);
      expect(controller.displayParagraph(book.id, '甲'), '乙');
      await controller.setGlobalTextRuleEnabled(later.id, false);
      await controller.saveGlobalTextRule(
        id: later.id,
        needle: '乙',
        replacement: '丁',
        scopeExclude: book.title,
      );
      final edited = controller.globalTextRules.first;
      expect(edited.scopeExclude, book.title);
      expect(edited.replacement, '丁');
      expect(edited.enabled, isFalse);
      await controller.deleteGlobalTextRule(later.id);
      expect(
        (await controller.repository.globalTextRules()).single.needle,
        '甲',
      );
    },
  );

  test(
    'Legado scope mirrors LIKE operand direction with bounded wildcards',
    () {
      final sample = controller.books.first.copyWith(title: 'Vol_😀%');
      final exact = GlobalTextRule(
        id: 'exact',
        needle: '旧',
        replacement: '新',
        scope: '规则：vol甲😀卷',
      );
      expect(exact.appliesTo(sample), isFalse);
      final legacy = exact.copyWith(scopeMatch: GlobalTextScopeMatch.legado);
      expect(legacy.appliesTo(sample), isTrue);
      expect(
        legacy.copyWith(scopeExclude: '排除 vol乙😀').appliesTo(sample),
        isFalse,
      );
      expect(legacy.appliesTo(sample.copyWith(title: 'vol😀卷')), isFalse);
      expect(
        legacy.copyWith(scope: '只允许其他书名').appliesTo(sample),
        isFalse,
        reason: 'a missing local source ID cannot match any nonempty scope',
      );
      final longIdentifier = sample.copyWith(title: '%${'a' * 2048}');
      expect(
        legacy
            .copyWith(scope: '', scopeExclude: '一个排除条件')
            .appliesTo(longIdentifier),
        isFalse,
        reason: 'an exclusion outside the comparison budget fails closed',
      );
      final persisted = GlobalTextRule.fromJson(legacy.toJson());
      expect(persisted.scopeMatch, GlobalTextScopeMatch.legado);
      expect(persisted.appliesTo(sample), isTrue);
    },
  );

  test(
    'title-only rules preserve nonblank titles and do not affect body',
    () async {
      final book = controller.books.first;
      await controller.saveGlobalTextRule(
        needle: '第一章 提示',
        replacement: '',
        scopeTitle: true,
        scopeContent: false,
      );
      await controller.saveGlobalTextRule(
        needle: '提示',
        replacement: '正篇',
        scopeTitle: true,
        scopeContent: false,
      );
      await controller.saveGlobalTextRule(
        needle: '提示',
        replacement: '原文',
        scopeTitle: false,
        scopeContent: true,
      );
      expect(controller.chapterTitleFormatter(book)('第一章 提示'), '第一章 正篇');
      expect(controller.displayParagraph(book.id, '第一章 提示'), '第一章 原文');
      expect(controller.globalTextRules.first.scopeTitle, isTrue);
      expect(controller.globalTextRules.first.scopeContent, isFalse);
      await controller.updateSettings(
        controller.settings.copyWith(cleanText: false),
      );
      expect(controller.chapterTitleFormatter(book)('第一章 提示'), '第一章 提示');
    },
  );

  test('editing an imported regex keeps its persisted match mode', () async {
    final book = controller.books.first;
    await controller.importGlobalTextRules([
      GlobalTextRule(
        id: 'external',
        needle: r'^第([0-9]+)章',
        replacement: r'第$1节',
        isRegex: true,
        scopeTitle: true,
        scopeContent: false,
      ),
    ]);
    final rule = controller.globalTextRules.single;
    await controller.saveGlobalTextRule(
      id: rule.id,
      needle: rule.needle,
      replacement: r'第$1卷',
    );
    expect(
      (await controller.repository.globalTextRules()).single.isRegex,
      isTrue,
    );
    expect(controller.chapterTitleFormatter(book)('第12章'), '第12卷');
    expect(controller.displayParagraph(book.id, '第12章'), '第12章');
  });

  test(
    'local rule import appends with new IDs and fails atomically over the cap',
    () async {
      await controller.saveGlobalTextRule(needle: '甲', replacement: '乙');
      final existing = controller.globalTextRules.single;
      await controller.importGlobalTextRules([
        existing.copyWith(
          needle: '丙',
          name: '导入',
          scopeTitle: true,
          scopeContent: false,
        ),
      ]);
      expect(controller.globalTextRules.map((rule) => rule.needle), ['甲', '丙']);
      expect(controller.globalTextRules.first.id, existing.id);
      expect(controller.globalTextRules.last.id, isNot(existing.id));
      expect(controller.globalTextRules.last.name, '导入');
      await expectLater(
        controller.importGlobalTextRules(List.filled(10, existing)),
        throwsFormatException,
      );
      expect(
        (await controller.repository.globalTextRules()).map(
          (rule) => rule.needle,
        ),
        ['甲', '丙'],
      );
    },
  );

  test('enable, edit, reorder, and delete stay within one book', () async {
    final book = controller.books.first;
    final other = controller.books.last;
    final first = await controller.addTextRule(book.id, '旧', '中');
    final second = await controller.addTextRule(book.id, '中', '新');
    expect(controller.displayParagraph(book.id, '旧'), '新');
    expect(controller.displayParagraph(other.id, '旧'), '旧');
    final before = controller.textRulesRevision(book.id);
    await controller.moveTextRule(book.id, second.id, -1);
    expect(controller.displayParagraph(book.id, '旧'), '中');
    await controller.setTextRuleEnabled(book.id, first.id, false);
    expect(controller.displayParagraph(book.id, '旧'), '旧');
    await controller.updateTextRule(book.id, first.id, '旧', '新');
    await controller.setTextRuleEnabled(book.id, first.id, true);
    expect(controller.displayParagraph(book.id, '旧'), '新');
    expect(controller.textRulesRevision(book.id), greaterThan(before));
    await controller.deleteTextRule(book.id, second.id);
    expect(controller.textRules(book.id), hasLength(1));
    expect(
      (await AppRepository(database).textRules(book.id)).single.id,
      first.id,
    );
  });

  test(
    'removing a book removes its rules and invalid inputs write nothing',
    () async {
      final book = controller.books.first;
      await controller.addTextRule(book.id, '旧', '新');
      await expectLater(
        controller.addTextRule(book.id, 'bad\n', 'x'),
        throwsFormatException,
      );
      await expectLater(
        controller.addTextRule('missing-book', '旧', '新'),
        throwsStateError,
      );
      for (var index = 0; index < BookTextRules.maxRulesPerBook - 1; index++) {
        await controller.addTextRule(book.id, 'a$index', 'b$index');
      }
      await expectLater(
        controller.addTextRule(book.id, 'over', 'limit'),
        throwsStateError,
      );
      expect(
        controller.textRules(book.id),
        hasLength(BookTextRules.maxRulesPerBook),
      );
      await controller.removeBook(book.id);
      expect(controller.textRules(book.id), isEmpty);
      expect(await AppRepository(database).textRules(book.id), isEmpty);
    },
  );
}
