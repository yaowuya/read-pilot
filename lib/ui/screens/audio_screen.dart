import 'dart:async';

import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import '../../services/book_text_rules.dart';
import '../../services/read_aloud.dart';
import '../components/book_cover.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../components/reader_toc_sheet.dart';
import '../design_icons.dart';
import '../theme.dart';

enum _ListenOption { voice, back, help }

/// Listening owns a temporary text cursor. Only an explicit, successful chapter
/// choice is returned to the reader; timer ticks and estimated seeks never are.
class AudioScreen extends StatefulWidget {
  const AudioScreen({
    super.key,
    required this.controller,
    required this.book,
    required this.chapterIndex,
    required this.paragraphIndex,
    required this.readAloud,
    required this.onChapterSelected,
  });

  final AppController controller;
  final Book book;
  final int chapterIndex, paragraphIndex;
  final ReadAloudController readAloud;

  /// The reader destination; null clears it after stepping back to the entry chapter.
  final ValueChanged<ReadingPosition?> onChapterSelected;

  @override
  State<AudioScreen> createState() => _AudioScreenState();
}

class _AudioScreenState extends State<AudioScreen> with WidgetsBindingObserver {
  late int _index;
  late ReadAloudText _script;
  int _cursor = 0, _playToken = 0, _sleepMinutes = 0;
  double _rate = 1;
  int? _drag;
  Timer? _tick, _sleep;
  bool _playing = false, _loading = false, _closed = false, _stale = false;
  bool get _available =>
      !_loading &&
      !_stale &&
      widget.readAloud.isSupported &&
      _script.text.isNotEmpty;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _index = widget.chapterIndex;
    _bind(widget.book.chapters[_index], widget.paragraphIndex);
    widget.controller.addListener(_onBookChanged);
  }

  void _bind(Chapter chapter, int paragraph) {
    final text = BookTextRules.applyChapter(
      chapter.paragraphs,
      widget.controller.effectiveTextRules(widget.book.id),
    );
    _script = ReadAloudText(text);
    _cursor = _script.safeOffset(
      ReadAloudText.paragraphOffset(text, paragraph),
    );
    _drag = null;
  }

  bool _sameChapter(int index) {
    final latest = widget.controller.book(widget.book.id);
    final entry = widget.book;
    return latest != null &&
        latest.sourceId == entry.sourceId &&
        latest.url == entry.url &&
        index >= 0 &&
        index < latest.chapters.length &&
        index < entry.chapters.length &&
        latest.chapters[index].id == entry.chapters[index].id &&
        latest.chapters[index].url == entry.chapters[index].url;
  }

  void _onBookChanged() {
    if (_closed || _stale || _sameChapter(_index)) return;
    _pause();
    setState(() => _stale = true);
  }

  void _pause() {
    ++_playToken;
    _tick?.cancel();
    if (_playing) unawaited(widget.readAloud.stop());
    _playing = false;
  }

  Future<void> _play() async {
    if (!_available || _closed) return;
    final token = ++_playToken;
    if (_cursor >= _script.text.length) _cursor = 0;
    setState(() => _playing = true);
    while (_cursor < _script.text.length) {
      final start = _cursor;
      final end = _script.chunkEnd(start);
      final chunk = _script.text.substring(start, end);
      if (chunk.trim().isNotEmpty) {
        // The system only confirms completion per utterance. Cap estimates at
        // this chunk, so slower voices never mark unspoken chunks complete.
        _tick = Timer.periodic(const Duration(seconds: 1), (timer) {
          if (token != _playToken) return;
          setState(
            () => _cursor = _script.safeOffset(
              (start + _script.offsetAfterSeconds(timer.tick.toDouble(), _rate))
                  .clamp(start, end - 1),
            ),
          );
        });
        final done = await widget.readAloud.start(chunk, rate: _rate);
        if (token != _playToken || _closed) return;
        _tick?.cancel();
        if (!done) break;
      }
      _cursor = end;
    }
    setState(() => _playing = false);
  }

  void _seek(int cursor, {double? rate}) {
    final resume = _playing;
    _pause();
    setState(() {
      _cursor = _script.safeOffset(cursor);
      _drag = null;
      if (rate != null) _rate = rate;
    });
    if (resume && _cursor < _script.text.length) unawaited(_play());
  }

  void _setTimer(int minutes) {
    _sleep?.cancel();
    setState(() => _sleepMinutes = minutes);
    if (minutes == 0) return;
    _sleep = Timer(Duration(minutes: minutes), () {
      if (_closed) return;
      _pause();
      setState(() => _sleepMinutes = 0);
    });
  }

  Future<void> _select(int index, {int? selectedParagraph}) async {
    if (_loading || _stale || !_sameChapter(index)) return;
    final resume = _playing;
    _pause();
    final token = _playToken;
    setState(() => _loading = true);
    try {
      // Remote chapters go through the same validated, cache-first path as reading.
      final chapter = await widget.controller.chapter(widget.book.id, index);
      if (_closed || !_sameChapter(index)) return;
      final paragraph = selectedParagraph ?? 0;
      setState(() {
        _index = index;
        _bind(chapter, paragraph);
        _loading = false;
      });
      // Previous/next restarts the audio, not the original reading page. A
      // directory selection always names a destination, even paragraph zero.
      widget.onChapterSelected(
        selectedParagraph == null && index == widget.chapterIndex
            ? null
            : ReadingPosition(chapterIndex: index, paragraphIndex: paragraph),
      );
      if (resume && token == _playToken) unawaited(_play());
    } catch (error) {
      if (mounted && !_closed) showOperationError(context, errorMessage(error));
    } finally {
      if (!_closed && _loading) setState(() => _loading = false);
    }
  }

  Future<void> _toc() async {
    final position = await openBookDirectory(
      context,
      controller: widget.controller,
      book: widget.book,
      currentChapterIndex: _index,
    );
    if (!_closed && position != null) {
      await _select(
        position.chapterIndex,
        selectedParagraph: position.paragraphIndex,
      );
    }
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _sleep?.cancel();
    _pause();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Also revoke auto-resume if a chapter request finishes in the background.
    if (!_closed && state != AppLifecycleState.resumed) setState(_pause);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _close();
    widget.controller.removeListener(_onBookChanged);
    super.dispose();
  }

  Future<T?> _choose<T>(
    String title,
    List<(T, String)> choices,
    T current,
    String note,
  ) => showModalBottomSheet<T>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(25, 0, 25, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(sheet).textTheme.titleLarge),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              children: [
                for (final (value, label) in choices)
                  ChoiceChip(
                    label: Text(label),
                    selected: current == value,
                    onSelected: (_) => Navigator.pop(sheet, value),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text(note, style: TextStyle(color: sheet.appColors.muted)),
          ],
        ),
      ),
    ),
  );

  String _rateLabel(double rate) =>
      '${rate.toString().replaceAll(RegExp(r'\.0$'), '')} ×';

  Future<void> _speed() async {
    final result = await _choose(
      '朗读速度',
      [
        for (final rate in const [.75, 1.0, 1.25, 1.5, 2.0])
          (rate, _rateLabel(rate)),
      ],
      _rate,
      '更改速度会从当前估算位置继续朗读。',
    );
    if (!_closed && result != null && result != _rate) {
      _seek(_cursor, rate: result);
    }
  }

  Future<void> _timer() async {
    final result = await _choose(
      '定时关闭',
      [
        for (final m in const [0, 15, 30, 45, 60])
          (m, m == 0 ? '不开启' : '$m 分钟'),
      ],
      _sleepMinutes,
      '到时间后停止当前朗读。',
    );
    if (!_closed && result != null) _setTimer(result);
  }

  Future<void> _more() async {
    final option = await showModalBottomSheet<_ListenOption>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(DesignIcons.volume),
              title: const Text('使用系统声音'),
              subtitle: const Text('优先使用设备已安装的离线中文声音'),
              onTap: () => Navigator.pop(sheet, _ListenOption.voice),
            ),
            ListTile(
              leading: const Icon(DesignIcons.bookOpen),
              title: const Text('回到正文'),
              onTap: () => Navigator.pop(sheet, _ListenOption.back),
            ),
            ListTile(
              leading: const Icon(DesignIcons.info),
              title: const Text('关于本次朗读'),
              onTap: () => Navigator.pop(sheet, _ListenOption.help),
            ),
          ],
        ),
      ),
    );
    if (!mounted || _closed || option == null) return;
    switch (option) {
      case _ListenOption.back:
        Navigator.of(context).pop();
      case _ListenOption.voice:
        showMessage(
          context,
          widget.readAloud.isSupported
              ? '朗读使用系统的离线中文声音，可在设备的语音设置中管理。'
              : '当前平台不支持本机朗读。',
        );
      case _ListenOption.help:
        showMessage(context, '系统朗读没有音轨时间；进度和前后 15 秒按字数与语速估算。');
    }
  }

  String _clock(int offset) {
    final seconds = _script.secondsAt(offset, _rate);
    return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  Widget _control(
    String key,
    String label,
    IconData icon,
    VoidCallback? action,
  ) => IconButton(
    key: Key(key),
    tooltip: label,
    icon: Icon(icon, size: 25),
    onPressed: action,
  );

  Widget _option(
    String key,
    IconData icon,
    String label,
    VoidCallback? action,
  ) => Expanded(
    child: TextButton(
      key: Key(key),
      onPressed: action,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 21),
          const SizedBox(height: 7),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final supported = widget.readAloud.isSupported;
    final cursor = _drag ?? _cursor;
    final length = _script.text.length;
    final nav = !_loading && !_stale;
    final status = _stale
        ? '书籍或来源已变更，请返回正文。'
        : _loading
        ? '正在加载章节…'
        : !supported
        ? '当前平台不支持本机朗读。'
        : _playing
        ? '正在朗读本章'
        : widget.readAloud.state == ReadAloudState.error
        ? '朗读失败，请检查设备中文语音后重试。'
        : '系统朗读 · 点播放开始';
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _close();
      },
      child: Scaffold(
        backgroundColor: context.appColors.surface,
        appBar: AppTopBar(
          title: '听书',
          onBack: () => Navigator.of(context).maybePop(),
          actions: [
            IconButton(
              tooltip: '听书选项',
              onPressed: _more,
              icon: const Icon(DesignIcons.ellipsis),
            ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(25, 31, 25, 24),
            children: [
              Center(
                child: BookCover(
                  book: book,
                  imageLoader: widget.controller.loadBookCover,
                  width: 150,
                  height: 220,
                ),
              ),
              const SizedBox(height: 30),
              Text(
                book.title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  color: context.appColors.ink,
                ),
              ),
              const SizedBox(height: 11),
              Text(
                '第 ${_index + 1} 章 · ${book.chapters[_index].title}',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.appColors.muted, fontSize: 12),
              ),
              const SizedBox(height: 22),
              Semantics(
                label: '听书进度（估算）',
                child: Slider(
                  key: const Key('audio-progress'),
                  value: cursor.toDouble(),
                  max: length == 0 ? 1 : length.toDouble(),
                  semanticFormatterCallback: (v) => '估算 ${_clock(v.round())}',
                  onChanged: _available
                      ? (v) => setState(
                          () => _drag = _script.safeOffset(v.round()),
                        )
                      : null,
                  onChangeEnd: (v) => _seek(v.round()),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('约 ${_clock(cursor)}'),
                  Text('约 ${_clock(length)}'),
                ],
              ),
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _control(
                    'audio-prev',
                    '上一章',
                    DesignIcons.skipBack,
                    nav && _index > 0 ? () => _select(_index - 1) : null,
                  ),
                  _control(
                    'audio-back',
                    '后退15秒（估算）',
                    DesignIcons.rotateCcw,
                    _available && cursor > 0
                        ? () => _seek(
                            cursor - _script.offsetAfterSeconds(15, _rate),
                          )
                        : null,
                  ),
                  if (supported)
                    FilledButton(
                      key: const Key('audio-toggle'),
                      onPressed: !_available
                          ? null
                          : () {
                              if (_playing) {
                                setState(_pause);
                              } else {
                                unawaited(_play());
                              }
                            },
                      style: FilledButton.styleFrom(
                        shape: const CircleBorder(),
                        minimumSize: const Size(66, 66),
                        padding: EdgeInsets.zero,
                      ),
                      child: Icon(
                        _playing ? DesignIcons.pause : DesignIcons.play,
                        size: 28,
                        semanticLabel: _playing ? '停止朗读' : '开始朗读',
                      ),
                    ),
                  _control(
                    'audio-forward',
                    '前进15秒（估算）',
                    DesignIcons.rotateCw,
                    _available && cursor < length
                        ? () => _seek(
                            cursor + _script.offsetAfterSeconds(15, _rate),
                          )
                        : null,
                  ),
                  _control(
                    'audio-next',
                    '下一章',
                    DesignIcons.skipForward,
                    nav && _index + 1 < book.chapters.length
                        ? () => _select(_index + 1)
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 28),
              Row(
                children: [
                  _option(
                    'audio-speed',
                    DesignIcons.gauge,
                    '${_rateLabel(_rate)} 语速',
                    _available ? _speed : null,
                  ),
                  _option(
                    'audio-timer',
                    DesignIcons.moon,
                    _sleepMinutes == 0 ? '定时关闭' : '$_sleepMinutes 分钟',
                    _available ? _timer : null,
                  ),
                  _option(
                    'audio-toc',
                    DesignIcons.list,
                    '目录',
                    nav ? _toc : null,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Text(status, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(
                '时间与跳转按字数估算，可能与实际朗读不同。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: context.appColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
