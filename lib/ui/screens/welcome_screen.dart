import 'package:flutter/material.dart';

import '../components/brand_mark.dart';
import '../components/common.dart';
import '../design_icons.dart';
import '../theme.dart';

/// Both choices work offline. The library decision is stored with the books.
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key, required this.onChoose});
  final Future<void> Function({required bool withExamples}) onChoose;

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  bool _saving = false;

  Future<void> _choose(bool examples) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.onChoose(withExamples: examples);
    } catch (error) {
      if (mounted) showOperationError(context, errorMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.appColors.surface,
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: CustomScrollView(
            slivers: [
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(36, 42, 36, 18),
                  child: Column(
                    children: [
                      const SizedBox(height: 35),
                      const BrandMark(size: 121),
                      const SizedBox(height: 27),
                      Semantics(
                        header: true,
                        child: const Text(
                          '阅读',
                          style: TextStyle(
                            fontFamily: 'NotoSerifSC',
                            fontSize: 34,
                            height: 1.3,
                            fontWeight: FontWeight.w500,
                            letterSpacing: 7,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      const Text(
                        '在字里行间\n遇见更宽的世界',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 21,
                          letterSpacing: 2,
                          height: 1.8,
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        '一个安静的阅读空间\n让每一次打开，都离书更近一点',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          height: 2.1,
                          color: context.appColors.muted,
                        ),
                      ),
                      const SizedBox(height: 43),
                      const Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 23,
                        runSpacing: 8,
                        children: [
                          _Feature(DesignIcons.bookOpen, '自在阅读'),
                          _Feature(DesignIcons.feather, '随手记录'),
                          _Feature(DesignIcons.sparkles, '读懂更多'),
                        ],
                      ),
                      const SizedBox(height: 24),
                      const Spacer(),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          key: const Key('welcome-start'),
                          onPressed: _saving ? null : () => _choose(false),
                          child: const Text('开始阅读'),
                        ),
                      ),
                      TextButton(
                        key: const Key('welcome-skip'),
                        onPressed: _saving ? null : () => _choose(true),
                        child: Text(
                          '先体验一下',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.appColors.muted,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '不必先登录，从你喜欢的书开始。\n先体验将加入公版示例，也可以使用空书架。',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.9,
                          color: context.appColors.muted,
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

class _Feature extends StatelessWidget {
  const _Feature(this.icon, this.label);
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        icon,
        size: 14,
        color: context.appTone(
          const Color(0xFF8F9AAC),
          context.appColors.muted,
        ),
      ),
      const SizedBox(width: 5),
      Text(
        label,
        style: TextStyle(
          fontSize: 10,
          color: context.appTone(
            const Color(0xFF748092),
            context.appColors.muted,
          ),
        ),
      ),
    ],
  );
}
