import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import '../application/local_reading_notes.dart';

typedef NoteFileSaver = Future<String?> Function(String name, Uint8List bytes);

String formatNotesText(List<LocalNoteEntry> entries) {
  final text = StringBuffer('读书笔记\n\n');
  for (final entry in entries) {
    final note = entry.note;
    text.writeln('《${entry.bookTitle}》');
    text.writeln(
      entry.canLocate
          ? '${entry.chapterTitle} · 第 ${note.paragraphIndex + 1} 段'
          : entry.chapterTitle,
    );
    if (note.quote.trim().isNotEmpty) text.writeln('摘录：${note.quote.trim()}');
    if (note.note.trim().isNotEmpty) text.writeln('想法：${note.note.trim()}');
    text.writeln();
  }
  return text.toString();
}

Future<String> exportNotesText(
  List<LocalNoteEntry> entries, {
  NoteFileSaver? save,
}) async {
  if (entries.isEmpty) return '还没有可导出的笔记。';
  final bytes = Uint8List.fromList(utf8.encode(formatNotesText(entries)));
  final name = '读书笔记-${DateTime.now().toIso8601String().substring(0, 10)}.txt';
  final path =
      await (save ??
          (name, bytes) => FilePicker.platform.saveFile(
            dialogTitle: '导出纯文本笔记',
            fileName: name,
            type: FileType.custom,
            allowedExtensions: ['txt'],
            bytes: bytes,
          ))(name, bytes);
  if (kIsWeb && save == null) return '已发起纯文本下载，请在浏览器下载列表查看。';
  return path == null ? '已取消导出。' : '已导出 ${entries.length} 条笔记为纯文本文件。';
}
