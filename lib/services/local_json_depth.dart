/// Checks nesting before decoding a user-selected local JSON document.
void checkLocalJsonDepth(String json, {required String label}) {
  const maxDepth = 64;
  var depth = 0;
  var inString = false;
  for (var index = 0; index < json.length; index++) {
    final unit = json.codeUnitAt(index);
    if (inString) {
      if (unit == 0x5c) {
        index++;
      } else if (unit == 0x22) {
        inString = false;
      }
      continue;
    }
    switch (unit) {
      case 0x22: // Double quote.
        inString = true;
      case 0x5b || 0x7b: // Opening bracket or brace.
        if (++depth > maxDepth) {
          throw FormatException('$label JSON 嵌套不能超过 $maxDepth 层。');
        }
      case 0x5d || 0x7d: // Closing bracket or brace.
        depth--;
    }
  }
}
