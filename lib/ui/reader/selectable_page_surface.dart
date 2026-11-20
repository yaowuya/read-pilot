import 'package:flutter/material.dart';

/// One tap recognizer competes normally with PageView's horizontal drag and
/// the paragraph's long press. No opaque gesture layer sits above the text.
class SelectablePageSurface extends StatelessWidget {
  const SelectablePageSurface({
    super.key,
    required this.child,
    required this.chromeVisible,
    required this.onTapZone,
  });
  final Widget child;
  final bool chromeVisible;
  final ValueChanged<int> onTapZone;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTapUp: (details) {
        // With the tools open, the exposed paper is one dismiss target.
        if (chromeVisible) {
          onTapZone(0);
          return;
        }
        final fraction = details.localPosition.dx / size.maxWidth;
        onTapZone(
          fraction < 1 / 3
              ? -1
              : fraction > 2 / 3
              ? 1
              : 0,
        );
      },
      child: Stack(
        children: [
          child,
          Positioned.fill(
            child: Row(
              children: [
                for (final zone in chromeVisible ? const [0] : const [-1, 0, 1])
                  Expanded(
                    child: Semantics(
                      container: true,
                      button: true,
                      label: zone == -1
                          ? '上一页'
                          : zone == 1
                          ? '下一页'
                          : chromeVisible
                          ? '收起阅读工具栏'
                          : '显示阅读工具栏',
                      onTap: () => onTapZone(zone),
                      child: const SizedBox.expand(),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
