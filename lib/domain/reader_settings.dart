enum ReaderTheme { paper, light, dark, sage, mist }

enum ReaderFlow { paged, scrolling }

/// Missing values use the reading draft; explicitly saved typography is kept.
class ReaderSettings {
  const ReaderSettings({
    this.theme = ReaderTheme.paper,
    this.flow = ReaderFlow.paged,
    this.fontSize = defaultFontSize,
    this.lineHeight = defaultLineHeight,
    this.paragraphSpacing = 20,
    this.brightness = 100,
    this.serif = true,
    this.boldText = false,
    this.tocDescending = false,
    this.cleanText = true,
    this.assistantEnabled = true,
    this.wifiOnlyDownloads = false,
  });

  static const double defaultFontSize = 19;
  static const double defaultLineHeight = 1.95;
  static const double minFontSize = 16;
  static const double maxFontSize = 32;

  final ReaderTheme theme;
  final ReaderFlow flow;
  final double fontSize;
  final double lineHeight;
  final double paragraphSpacing;

  /// Reading-surface brightness in percent; does not alter the device setting.
  final double brightness;
  final bool serif;
  final bool boldText;
  final bool tocDescending;
  final bool cleanText;
  final bool assistantEnabled;

  /// 仅限制后台预读和批量缓存，不拦截用户正在打开的章节。
  final bool wifiOnlyDownloads;

  ReaderSettings copyWith({
    ReaderTheme? theme,
    ReaderFlow? flow,
    double? fontSize,
    double? lineHeight,
    double? paragraphSpacing,
    double? brightness,
    bool? serif,
    bool? boldText,
    bool? tocDescending,
    bool? cleanText,
    bool? assistantEnabled,
    bool? wifiOnlyDownloads,
  }) => ReaderSettings(
    theme: theme ?? this.theme,
    flow: flow ?? this.flow,
    fontSize: _bounded(
      fontSize ?? this.fontSize,
      minFontSize,
      maxFontSize,
      defaultFontSize,
    ),
    lineHeight: _bounded(
      lineHeight ?? this.lineHeight,
      1.4,
      2.4,
      defaultLineHeight,
    ),
    paragraphSpacing: _bounded(
      paragraphSpacing ?? this.paragraphSpacing,
      0,
      40,
      20,
    ),
    brightness: _bounded(brightness ?? this.brightness, 65, 100, 100),
    serif: serif ?? this.serif,
    boldText: boldText ?? this.boldText,
    tocDescending: tocDescending ?? this.tocDescending,
    cleanText: cleanText ?? this.cleanText,
    assistantEnabled: assistantEnabled ?? this.assistantEnabled,
    wifiOnlyDownloads: wifiOnlyDownloads ?? this.wifiOnlyDownloads,
  );

  factory ReaderSettings.fromJson(Map<String, dynamic> json) => ReaderSettings(
    theme: ReaderTheme.values.firstWhere(
      (theme) => theme.name == json['theme'],
      orElse: () => ReaderTheme.paper,
    ),
    flow: ReaderFlow.values.firstWhere(
      (flow) => flow.name == json['flow'],
      orElse: () => ReaderFlow.paged,
    ),
    fontSize: _bounded(
      json['fontSize'],
      minFontSize,
      maxFontSize,
      defaultFontSize,
    ),
    lineHeight: _bounded(json['lineHeight'], 1.4, 2.4, defaultLineHeight),
    paragraphSpacing: _bounded(json['paragraphSpacing'], 0, 40, 20),
    brightness: _bounded(json['brightness'], 65, 100, 100),
    serif: json['serif'] != false,
    boldText: json['boldText'] == true,
    tocDescending: json['tocDescending'] == true,
    cleanText: json['cleanText'] != false,
    assistantEnabled: json['assistantEnabled'] != false,
    wifiOnlyDownloads: json['wifiOnlyDownloads'] == true,
  );

  static double _bounded(
    Object? value,
    double min,
    double max,
    double fallback,
  ) => value is num && value.isFinite
      ? value.toDouble().clamp(min, max)
      : fallback;

  /// 设备的网络与通用偏好不随排版预设、v1 备份迁移。
  Map<String, dynamic> toJson({bool localPreferences = true}) => {
    if (localPreferences) ...{
      'cleanText': cleanText,
      'assistantEnabled': assistantEnabled,
      'wifiOnlyDownloads': wifiOnlyDownloads,
    },
    'theme': theme.name,
    'flow': flow.name,
    'fontSize': fontSize,
    'lineHeight': lineHeight,
    'paragraphSpacing': paragraphSpacing,
    'brightness': brightness,
    'serif': serif,
    'boldText': boldText,
    'tocDescending': tocDescending,
  };
}
