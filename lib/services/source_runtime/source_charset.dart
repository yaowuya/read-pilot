import 'dart:convert';

import 'package:charset/charset.dart';

/// Normalizes a declared charset the way HTTP and HTML meta tags spell it.
String normalizeSourceCharset(String? declared) =>
    declared?.trim().toLowerCase().replaceAll('_', '-') ?? '';

/// Encodings this runtime can request and decode.
///
/// `null` means the name is not supported. Empty, UTF-8 and US-ASCII map to
/// [utf8]. GBK stays the Chinese default; Shift-JIS, EUC-KR and EUC-JP are the
/// other codecs already shipped with `package:charset`.
Encoding? encodingForSourceCharset(String normalized) {
  if (normalized.isEmpty ||
      normalized == 'utf-8' ||
      normalized == 'utf8' ||
      normalized == 'us-ascii') {
    return utf8;
  }
  if (_gbk.contains(normalized)) return gbk;
  if (_shiftJis.contains(normalized)) return shiftJis;
  if (_eucKr.contains(normalized)) return eucKr;
  if (_eucJp.contains(normalized)) return eucJp;
  return null;
}

const _gbk = {'gbk', 'gb2312', 'cp936', 'windows-936'};
const _shiftJis = {
  'shift-jis',
  'sjis',
  'windows-31j',
  'ms932',
  'cp932',
  'x-sjis',
};
const _eucKr = {'euc-kr', 'ks-c-5601-1987', 'cp949'};
const _eucJp = {'euc-jp'};
