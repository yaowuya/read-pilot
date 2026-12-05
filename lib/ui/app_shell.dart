import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../application/app_controller.dart';
import '../domain/book.dart';
import 'components/book_details.dart';
import 'components/brand_mark.dart';
import 'components/common.dart';
import 'components/discovery_edge_back.dart';
import 'screens/app_settings_screen.dart';
import 'screens/backup_screen.dart';
import 'screens/bookshelf_screen.dart';
import 'screens/discover_screen.dart';
import 'screens/import_screen.dart';
import 'screens/notes_screen.dart';
import 'screens/profile_screen.dart';
import 'screens/reader_screen.dart';
import 'screens/reading_history_screen.dart';
import 'screens/search_screen.dart';
import 'screens/sources_screen.dart';
import 'screens/welcome_screen.dart';
import 'design_icons.dart';
import 'theme.dart';

typedef LocalBookFilePicker = Future<List<LocalImportFile>?> Function();

/// 从书架进入，其他主标签首次选中时才挂载，切走时保留页面状态。
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.controller, this.pickLocalFiles});
  final AppController controller;
  final LocalBookFilePicker? pickLocalFiles;
  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int _selected = 0;
  final _visitedTabs = <int>{0};
  bool _importing = false;
  bool _opening = false;
  bool _nestedShelf = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 首帧只画书架。书源等数据从这一帧之后再读。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_preloadLibraryRest());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.controller.resumeSourceChecks();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 失败先留在书架上。下一次进入搜索、发现或阅读会重试并提示。
  Future<void> _preloadLibraryRest() async {
    try {
      await widget.controller.ensureLibraryRest();
    } catch (_) {
      // 书架已经可见，这里不打断首屏。
    }
  }

  Future<bool> _whenLibraryRestReady() async {
    try {
      await widget.controller.ensureLibraryRest();
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
      return false;
    }
    return mounted;
  }

  // 设计稿固定底部三项；书源管理属于维护型功能，按稿收进「我的」。
  static const _labels = ['书架', '发现', '我的'];
  static const _icons = [
    DesignIcons.tabShelf,
    DesignIcons.tabDiscover,
    DesignIcons.tabProfile,
  ];

  void _select(int index) {
    setState(() {
      _visitedTabs.add(index);
      _selected = index;
    });
  }

  Future<void> _open(
    Book book, {
    ReadingPosition? position,
    BuildContext? origin,
  }) async {
    if (_opening) return;
    final page = origin ?? context;
    _opening = true;
    try {
      await widget.controller.ensureLibraryRest();
      if (!mounted) return;
      final added = await widget.controller.addBook(book);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          settings: RouteSettings(
            name: '/read/${Uri.encodeComponent(added.id)}',
          ),
          builder: (_) => ReaderScreen(
            controller: widget.controller,
            bookId: added.id,
            initialPosition: position,
          ),
        ),
      );
    } catch (error) {
      if (page.mounted) {
        showOperationError(page, errorMessage(error), title: '打开书籍失败');
      }
    } finally {
      _opening = false;
    }
  }

  BookDetails _bookDetails(
    Book book, {
    List<Book> searchCandidates = const [],
  }) => BookDetails(
    book: book,
    controller: widget.controller,
    onRead: _open,
    onReadAt: (book, anchor) => _open(book, position: anchor),
    onOpenNotes: (displayed) => _notes(displayed.id),
    searchCandidates: searchCandidates,
  );

  Future<void> _details(
    Book book, {
    List<Book> searchCandidates = const [],
  }) async {
    if (!await _whenLibraryRestReady()) return;
    _push(_bookDetails(book, searchCandidates: searchCandidates));
  }

  void _discoveryDetails(Book book) =>
      _push(DiscoveryEdgeBack(child: _bookDetails(book)));

  Future<List<LocalImportFile>?> _pickLocalFiles() async {
    final picker = widget.pickLocalFiles;
    if (picker != null) return picker();

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['txt', 'epub'],
      allowMultiple: true,
      withData: true,
    );
    if (result == null) return null;

    final files = <LocalImportFile>[];
    for (final file in result.files) {
      final bytes = file.bytes;
      if (bytes == null) {
        throw const FormatException('无法读取文件，请重新选择本地 TXT 或 EPUB。');
      }
      files.add((bytes: bytes, fileName: file.name));
    }
    return files;
  }

  Future<bool> _import() async {
    if (_importing) return false;
    _importing = true;
    try {
      final files = await _pickLocalFiles();
      if (!mounted || files == null || files.isEmpty) return false;
      final books = await widget.controller.importLocalFiles(files);
      if (mounted) {
        _select(0);
        final message = switch (books.length) {
          0 => '所选书籍已在书架中。',
          1 => '《${books.single.title}》已加入书架。',
          _ => '已导入 ${books.length} 本书。',
        };
        showMessage(context, message);
      }
      return true;
    } finally {
      _importing = false;
    }
  }

  void _push(Widget screen) =>
      Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen));

  Future<void> _sources() async {
    if (!await _whenLibraryRestReady()) return;
    _push(SourcesScreen(controller: widget.controller));
  }

  void _importScreen() => _push(
    ImportScreen(
      controller: widget.controller,
      onPickFiles: _import,
      onSampleAdded: () => _select(0),
      onSources: _sources,
    ),
  );

  Future<void> _backup() async {
    if (!await _whenLibraryRestReady()) return;
    _push(BackupScreen(controller: widget.controller));
  }

  Future<void> _settings() async {
    if (!await _whenLibraryRestReady()) return;
    _push(
      AppSettingsScreen(
        controller: widget.controller,
        onSources: _sources,
        onBackup: _backup,
      ),
    );
  }

  Future<void> _search() async {
    if (!await _whenLibraryRestReady()) return;
    _push(
      SearchScreen(
        controller: widget.controller,
        onDetails: _details,
        onRemoteDetails: (book, candidates) =>
            _details(book, searchCandidates: candidates),
        onManageSources: _sources,
      ),
    );
  }

  Future<void> _notes([String? bookId]) async {
    if (!await _whenLibraryRestReady()) return;
    _push(
      Builder(
        builder: (page) => NotesScreen(
          bookId: bookId,
          controller: widget.controller,
          onOpen: (note) {
            final book = widget.controller.book(note.bookId);
            if (book == null) return;
            _open(
              book,
              origin: page,
              position: ReadingPosition(
                chapterIndex: note.chapterIndex,
                paragraphIndex: note.paragraphIndex,
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _history() async {
    if (!await _whenLibraryRestReady()) return;
    _push(
      Builder(
        builder: (page) => ReadingHistoryScreen(
          controller: widget.controller,
          onResume: (book) => _open(book, origin: page),
          onOpen: (activity) {
            final book = widget.controller.book(activity.bookId);
            if (book == null ||
                book.sourceId != activity.sourceId ||
                activity.chapterIndex < 0 ||
                activity.chapterIndex >= book.chapters.length ||
                book.chapters[activity.chapterIndex].id != activity.chapterId) {
              showOperationError(page, '书籍来源或章节已变化，无法打开这条阅读足迹。');
              return;
            }
            _open(
              book,
              origin: page,
              position: ReadingPosition(chapterIndex: activity.chapterIndex),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) => widget.controller.needsLibraryChoice
          ? WelcomeScreen(onChoose: widget.controller.chooseInitialLibrary)
          : LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 1000;
                final content = IndexedStack(
                  index: _selected,
                  children: [
                    BookshelfScreen(
                      controller: widget.controller,
                      onOpen: _open,
                      onDetails: _details,
                      onImport: _importScreen,
                      onDiscover: () => _select(1),
                      onSearch: _search,
                      onSources: _sources,
                      active: _selected == 0,
                      onNestedChanged: (nested) {
                        if (mounted && nested != _nestedShelf) {
                          setState(() => _nestedShelf = nested);
                        }
                      },
                    ),
                    // 未访问的槽位只占位，避免书架首帧触发其他页的初始化。
                    if (_visitedTabs.contains(1))
                      DiscoverScreen(
                        active: _selected == 1,
                        controller: widget.controller,
                        onDetails: _discoveryDetails,
                        onOpen: _open,
                        onSources: _sources,
                        onImport: _importScreen,
                      )
                    else
                      const SizedBox.shrink(),
                    if (_visitedTabs.contains(2))
                      ProfileScreen(
                        controller: widget.controller,
                        onNotes: _notes,
                        onHistory: _history,
                        onSources: _sources,
                        onImport: _importScreen,
                        onBackup: _backup,
                        onSettings: _settings,
                      )
                    else
                      const SizedBox.shrink(),
                  ],
                );
                return Scaffold(
                  // No global app bar: every screen owns its own header (the shelf has
                  // its title row, discover its own toolbar), and a brand bar on top of
                  // them only repeated the product name.
                  body: SafeArea(
                    top: true,
                    bottom: false,
                    child: Row(
                      children: [
                        if (wide)
                          SizedBox(
                            width: 224,
                            child: ColoredBox(
                              color: context.appColors.surface,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 22,
                                  vertical: 36,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Padding(
                                      padding: EdgeInsets.only(left: 12),
                                      child: Row(
                                        children: [
                                          BrandMark(),
                                          SizedBox(width: 14),
                                          Text(
                                            '阅读',
                                            style: TextStyle(
                                              fontSize: 26,
                                              fontWeight: FontWeight.w600,
                                              letterSpacing: 3,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Padding(
                                      padding: EdgeInsets.only(
                                        left: 12,
                                        top: 14,
                                      ),
                                      child: Text(
                                        '让阅读，自由发生',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: context.appColors.muted,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 44),
                                    for (
                                      var index = 0;
                                      index < _labels.length;
                                      index++
                                    )
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 10,
                                        ),
                                        child: Material(
                                          color: _selected == index
                                              ? context.appTone(
                                                  const Color(0xFFEEF0F3),
                                                  context.appColors.panel,
                                                )
                                              : Colors.transparent,
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          child: InkWell(
                                            key: Key('nav-$index'),
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            onTap: () => _select(index),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 18,
                                                    vertical: 15,
                                                  ),
                                              child: Row(
                                                children: [
                                                  Icon(
                                                    _icons[index],
                                                    size: 21,
                                                    color: _selected == index
                                                        ? context.appColors.ink
                                                        : context
                                                              .appColors
                                                              .muted,
                                                  ),
                                                  const SizedBox(width: 16),
                                                  Text(
                                                    _labels[index],
                                                    style: TextStyle(
                                                      fontSize: 15,
                                                      fontWeight:
                                                          _selected == index
                                                          ? FontWeight.w600
                                                          : FontWeight.w400,
                                                      color: _selected == index
                                                          ? context
                                                                .appColors
                                                                .ink
                                                          : context
                                                                .appColors
                                                                .muted,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    const SizedBox(height: 14),
                                    Material(
                                      color: Colors.transparent,
                                      borderRadius: BorderRadius.circular(10),
                                      child: InkWell(
                                        key: const Key('nav-sources'),
                                        borderRadius: BorderRadius.circular(10),
                                        onTap: _sources,
                                        child: Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 18,
                                            vertical: 15,
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                Icons.language_outlined,
                                                size: 21,
                                                color: context.appColors.muted,
                                              ),
                                              SizedBox(width: 16),
                                              Text(
                                                '书源管理',
                                                style: TextStyle(
                                                  fontSize: 15,
                                                  color:
                                                      context.appColors.muted,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    const Spacer(),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            '在书页之间，\n遇见自己。',
                                            style: TextStyle(
                                              fontSize: 17,
                                              height: 1.9,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                          const SizedBox(height: 26),
                                          Row(
                                            children: [
                                              Icon(
                                                Icons.shield_outlined,
                                                size: 16,
                                                color: context.appColors.muted,
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                '本地阅读 · ${widget.controller.books.length} 本书',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color:
                                                      context.appColors.muted,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        Expanded(
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 1180),
                              child: content,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  bottomNavigationBar: wide || (_selected == 0 && _nestedShelf)
                      ? null
                      : _TabBar(selected: _selected, onSelect: _select),
                );
              },
            ),
    );
  }
}

/// 设计稿 `.tabbar`：白底三等分，选中项深色字、蓝色 4px 圆点。
class _TabBar extends StatelessWidget {
  const _TabBar({required this.selected, required this.onSelect});
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: context.appColors.surface,
      border: Border(top: BorderSide(color: context.appColors.line)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
        child: SizedBox(
          height: 56,
          child: Row(
            children: [
              for (
                var index = 0;
                index < _AppShellState._labels.length;
                index++
              )
                Expanded(
                  child: InkWell(
                    key: Key('nav-$index'),
                    onTap: () => onSelect(index),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _AppShellState._icons[index],
                          size: 24,
                          color: selected == index
                              ? context.appTone(
                                  const Color(0xFF202833),
                                  context.appColors.ink,
                                )
                              : context.appTone(
                                  const Color(0xFF999FA9),
                                  context.appColors.muted,
                                ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _AppShellState._labels[index],
                          style: TextStyle(
                            fontSize: 10,
                            height: 1.1,
                            fontWeight: selected == index
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: selected == index
                                ? context.appTone(
                                    const Color(0xFF202833),
                                    context.appColors.ink,
                                  )
                                : context.appTone(
                                    const Color(0xFF999FA9),
                                    context.appColors.muted,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
