/// 仅本机的备份操作记录和配置草稿；没有账户、密码、令牌或网络客户端。
class LocalBackupOptions {
  const LocalBackupOptions({
    this.endpoint,
    this.automatic = false,
    this.lastExportRequest,
  });

  final String? endpoint;
  final bool automatic;
  final DateTime? lastExportRequest;

  /// 只接收不含认证信息的 HTTPS 地址。空白清除配置；错误不回显用户输入。
  static String? validateEndpoint(String value) {
    final text = value.trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    if (text.length > 512 ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        uri.hasQuery ||
        uri.hasFragment ||
        text.contains('\\') ||
        text.runes.any((c) => c <= 32 || c == 127)) {
      throw const FormatException('请输入 HTTPS 服务器地址，不要包含账号、密码、查询参数或片段。');
    }
    return uri.toString();
  }
}
