import 'package:flutter/material.dart';
import '../../domain/reader_mark.dart';
import '../design_icons.dart';
import '../theme.dart';
import 'common.dart';

class SelectedNoteSheet extends StatefulWidget {
  const SelectedNoteSheet({
    super.key,
    required this.quote,
    required this.onSave,
    this.initialNote = '',
  });
  final String quote, initialNote;
  final Future<void> Function(String) onSave;
  @override
  State<SelectedNoteSheet> createState() => _SelectedNoteSheetState();
}

class _SelectedNoteSheetState extends State<SelectedNoteSheet> {
  late final _input = TextEditingController(text: widget.initialNote);
  bool _busy = false;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onSave(_input.text.trim());
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showOperationError(context, errorMessage(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        25,
        10,
        25,
        25 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 33,
              height: 4,
              decoration: BoxDecoration(
                color: context.appTone(
                  const Color(0xffdfe3e9),
                  context.appColors.line,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const Expanded(
                child: Text(
                  '写下此刻的想法',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w500),
                ),
              ),
              IconButton(
                tooltip: '关闭笔记',
                onPressed: _busy ? null : () => Navigator.pop(context),
                icon: Icon(
                  DesignIcons.close,
                  size: 19,
                  color: context.appTone(
                    const Color(0xff8e96a3),
                    context.appColors.muted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 2, 0, 2),
            decoration: const BoxDecoration(
              border: Border(
                left: BorderSide(width: 2, color: Color(0xffd1b963)),
              ),
            ),
            child: Text(
              widget.quote,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'NotoSerifSC',
                fontSize: 13,
                height: 1.9,
                color: context.appTone(
                  const Color(0xff75737b),
                  context.appColors.muted,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('selected-note-input'),
            controller: _input,
            minLines: 3,
            maxLines: 5,
            maxLength: ReaderMark.maxNoteCharacters,
            style: const TextStyle(fontSize: 13, height: 1.8),
            decoration: InputDecoration(
              hintText: '这一句，让你想到了什么？',
              hintStyle: TextStyle(
                fontSize: 13,
                color: context.appTone(
                  const Color(0xff858b96),
                  context.appColors.muted,
                ),
              ),
              contentPadding: EdgeInsets.symmetric(vertical: 12),
              counterText: '',
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
            ),
          ),
          Row(
            children: [
              const Icon(DesignIcons.lock, size: 13),
              const SizedBox(width: 5),
              const Expanded(
                child: Text('仅自己可见', style: TextStyle(fontSize: 11)),
              ),
              FilledButton(
                key: const Key('selected-note-save'),
                onPressed: _busy ? null : _save,
                style: FilledButton.styleFrom(minimumSize: const Size(90, 40)),
                child: Text(_busy ? '保存中…' : '保存'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
