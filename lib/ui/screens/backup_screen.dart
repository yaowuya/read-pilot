import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/local_backup_options.dart';
import '../components/common.dart';
import '../components/design.dart';
import '../components/local_backup_panel.dart';
import '../design_icons.dart';
import '../theme.dart';

/// 只有用户选择文件后才导出或恢复；云端配置只作为本机草稿。
class BackupScreen extends StatelessWidget {
  const BackupScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppTopBar(
      onBack: () => Navigator.of(context).maybePop(),
      title: '备份与同步',
    ),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        4,
        AppSpacing.page,
        28,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 28, bottom: 26),
          child: Column(
            children: [
              Icon(
                Icons.cloud_done_outlined,
                size: 48,
                color: context.appTone(
                  const Color(0xFF7F9EC7),
                  context.appColors.blue,
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                '让阅读有迹可循',
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 9),
              Text(
                '书架、进度和笔记，都值得好好保存',
                style: TextStyle(fontSize: 11, color: context.appColors.muted),
              ),
            ],
          ),
        ),
        LocalBackupPanel(
          controller: controller,
          syncOptions: _SyncOptions(controller: controller),
        ),
        const InfoNote(
          lines: [
            '备份不会上传到任何服务器。',
            '备份包含可恢复的本地章节，不是原始 TXT 或 EPUB 文件的副本；请另外保管原文件。',
          ],
        ),
      ],
    ),
  );
}

class _SyncOptions extends StatefulWidget {
  const _SyncOptions({required this.controller});
  final AppController controller;
  @override
  State<_SyncOptions> createState() => _SyncOptionsState();
}

class _SyncOptionsState extends State<_SyncOptions> {
  late var _options = widget.controller.repository.localBackupOptions();
  bool _saving = false;

  Future<void> _save(Future<void> Function() persist) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await persist();
      if (mounted) {
        setState(
          () => _options = widget.controller.repository.localBackupOptions(),
        );
      }
    } catch (_) {
      if (mounted) showOperationError(context, '未能保存本机偏好，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _configure(LocalBackupOptions value) async {
    var input = value.endpoint ?? '';
    String? error;
    final endpoint = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          scrollable: true,
          title: const Text('WebDAV 配置'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('仅在本机保存服务器地址，不联网、不验证连接。请勿填写用户名、密码、令牌或分享链接。'),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('backup-endpoint'),
                initialValue: input,
                autocorrect: false,
                enableSuggestions: false,
                maxLength: 512,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: '服务器地址',
                  hintText: 'https://example.com/dav/',
                  errorText: error,
                  errorMaxLines: 3,
                ),
                onChanged: (text) => input = text,
              ),
            ],
          ),
          actions: [
            if (value.endpoint != null)
              TextButton(
                onPressed: () => Navigator.pop(ctx, ''),
                child: const Text('清除地址'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const Key('backup-endpoint-save'),
              onPressed: () {
                try {
                  Navigator.pop(
                    ctx,
                    LocalBackupOptions.validateEndpoint(input) ?? '',
                  );
                } on FormatException catch (e) {
                  refresh(() => error = e.message);
                }
              },
              child: const Text('保存到本机'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || endpoint == null) return;
    await _save(
      () => widget.controller.repository.saveBackupEndpoint(endpoint),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _options,
    builder: (context, snapshot) {
      final value = snapshot.data;
      final ready =
          value != null &&
          !_saving &&
          snapshot.connectionState == ConnectionState.done;
      if (snapshot.hasError) {
        return TextButton(
          onPressed: () => setState(
            () => _options = widget.controller.repository.localBackupOptions(),
          ),
          child: const Text('无法读取同步偏好 · 重试'),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              border: Border.all(color: context.appColors.line),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'WebDAV 同步',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    TextButton(
                      key: const Key('backup-webdav'),
                      onPressed: ready ? () => _configure(value) : null,
                      child: Text(value?.endpoint == null ? '去设置' : '查看配置'),
                    ),
                  ],
                ),
                Text(
                  value?.endpoint == null
                      ? '仅配置本机地址 · 不联网'
                      : '地址已保存到本机 · 未连接服务器',
                  style: TextStyle(
                    color: context.appColors.muted,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '不保存账号或密码，也不会上传书籍与笔记。',
                  style: TextStyle(
                    color: context.appColors.muted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          ListRow(
            icon: DesignIcons.cloud,
            title: '自动备份',
            subtitle: '只记住本机偏好；未运行自动备份或云同步。',
            trailing: SwitchDot(
              key: const Key('backup-automatic'),
              value: value?.automatic ?? false,
              semanticLabel: '自动备份偏好',
              onChanged: ready
                  ? (v) => _save(
                      () => widget.controller.repository
                          .saveAutoBackupPreference(v),
                    )
                  : null,
            ),
          ),
        ],
      );
    },
  );
}
