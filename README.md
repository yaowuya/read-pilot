# 阅读

一个用 Flutter 独立实现的、离线优先的中文阅读应用。阅读体验参考微信读书的简洁布局，书源机制参考 Legado 的声明式规则，但不复制微信读书品牌素材，也不移植 Legado 的 Kotlin 实现。

![阅读启动图标](assets/branding/icon-32.png)

启动图标是钴蓝底（`#1F53EE`）上的暖白书页（`#FFFDF7`）；上扬的右页和留白书脊在小尺寸下仍能辨认。应用内标志使用同一[图标母版](assets/branding/icon-master.png)，各平台图标可用 `python -I tool/generate_brand_assets.py` 重新生成。界面仍使用原有蓝灰配色，名称仍为“阅读”；包名、Bundle ID 和数据库标识均未改动，兼容现有安装与阅读数据。

## 当前功能

- **书架**：搜索书名/作者、在读/已读筛选、排序、网格/列表切换、书籍详情与移除确认。
- **离线书库**：首次打开可选择空书架或体验含三本节选的示例书架；不改已有书架。发现页提供六部已标注出处的公版节选。
- **本地导入**：支持 TXT（最大 2 MiB，自动识别中文章节）及无 DRM 的本地 EPUB（最大 20 MiB）。可先预览示例再决定是否入架；取消文件选择不会离开导入页。
- **阅读器**：分页模式下，从章首向前翻进入上一章末页，从章末向后翻进入下一章首页。缓存命中直接显示正文；网络慢时保留当前页，下载完成再切换。工具栏的「上一章 / 下一章」直接跳到目标章首。字号和视口变化后按原段落恢复，而不是按旧页码定位。
- **翻页与工具栏**：分页时点正文左右两侧可瞬间翻页，拖动仍跟手。点中间打开工具栏后，再点正文任意位置只收起工具栏，不会误翻页；也可拖动上一章和下一章之间的圆点进度条定位。
- **书签与笔记**：收藏当前段落、添加想法、回到原文、删除笔记，均保存在本机。
- **跟随系统外观**：设备开启深色模式时，书架、弹窗和阅读正文自动切换到夜间；关闭深色模式后，界面恢复浅色，正文恢复原先选的纸色。无需重启，不会改写阅读偏好或进度。
- **阅读偏好**：默认纸色、19 号宋体、1.95 倍行距。宋体与黑体都随包离线可用；字号（16–32）、行距、阅读页亮度及配色可调整并保存，不改变设备亮度。
- **自己的书源**：从 JSON、文件或网址导入。书籍目录保存到本机；打开长目录时仅构建可见行。打开网络书时先显示当前章，再在后台预取最多 10 个相邻章节（不含当前章），下一章和上一章优先，剩余额度用于后续章节，书尾向前补足。缓存命中不重复请求，换章不需等整个窗口。
- **响应式布局**：手机底部导航、宽屏侧栏、限制行长的正文阅读区。

这不是完整 Legado 引擎，也不是微信读书服务的客户端。Android 听书依赖系统 TTS，屏幕标注的秒数按文本估算，不是音频文件的时长。阅读助手只引用本机正文和笔记；WebDAV 配置只保存在本机，不会上传。当前不提供账号、社交、付费商城、PDF 或仿真翻页。

## 本机开发环境

Flutter SDK 按指定位置安装：

- `D:\ProgramFiles\flutter`
- Flutter **3.47.8 stable** / Dart **3.13.7**
- 原始发行包经过官方发布索引所给 SHA-256 校验。
- 没有修改全局 PATH 或代理设置。以下命令使用 SDK 的绝对路径，适用于 Git Bash。

安装依赖（网络较差时使用 Flutter 中国镜像）：

```bash
PUB_HOSTED_URL=https://pub.flutter-io.cn FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn "D:/ProgramFiles/flutter/bin/flutter" pub get
```

开发运行：

```bash
NO_PROXY=localhost,127.0.0.1,::1 no_proxy=localhost,127.0.0.1,::1 "D:/ProgramFiles/flutter/bin/flutter" run -d chrome --web-port=5173
```

本机已有 HTTP 代理。`NO_PROXY` 仅对这条命令生效，避免 Flutter 的本地调试 WebSocket 被代理截走。

## 验证与构建

完成显式依赖安装后，重复验证使用 `--no-pub`，避免验证命令重新解析锁定依赖或重复触发本机原生插件设置。依赖有意变更时，先重新执行上面的镜像安装命令并检查 `pubspec.lock`。

静态分析：

```bash
"D:/ProgramFiles/flutter/bin/flutter" analyze --no-pub
```

自动化测试：

```bash
NO_PROXY=localhost,127.0.0.1,::1 no_proxy=localhost,127.0.0.1,::1 "D:/ProgramFiles/flutter/bin/flutter" test --no-pub
```

Web 生产构建（CanvasKit 等渲染资源随包部署）：

```bash
FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn "D:/ProgramFiles/flutter/bin/flutter" build web --release --no-pub --no-web-resources-cdn
```

构建结果位于 `build/web/`。应通过 HTTP 服务器访问，不要直接双击 `index.html`：

```bash
python -I -m http.server 4173 --bind 127.0.0.1 --directory build/web
```

打开 <http://localhost:4173>。Claude 桌面应用的预览启动配置保存在 [.claude/launch.json](.claude/launch.json)。如果该预览服务器已经运行，不要再次占用同一个端口。

### 平台状态

| 平台 | 本次状态 |
| --- | --- |
| Web | 已生成并运行 production build；详细结果见验证记录 |
| Android | 已发布的 0.1.2+2 验证了长目录与下一章缓存；当前修复包另在 MuMu Android 15 验证了双向翻章和额外 10 章自动缓存，见[对照与实测](<docs/DESIGN_PAGE_FIDELITY.md>)。两者均为项目调试证书签名的 Release APK，不是商店发行签名 |
| iOS | 原生工程已生成；本机为 Windows，未编译或验证 iOS |
| Windows | 原生工程、名称和图标已准备；实际构建被系统未启用符号链接支持阻止，未生成 EXE |

Windows 打包需要设备管理员提供符号链接权限或开启 Windows 开发者模式；本次没有自动更改该系统设置。原生 Android/iOS 默认遵守平台的 HTTPS 策略，明文 HTTP 书源可能被系统拦截；本地 HTTP fixture 仅在 Web 中验收。

## 书源不是“万能解析”

支持 **Legado 声明式 CSS 子集 v1**：

- `bookSourceType: 0`，四类 JSON 规则对象也可编码为 JSON 字符串。
- 显式 `@CSS:`、单个 CSS 选择器、`@text` / `@ownText` / `@textNodes` / `@html` / 属性提取。
- HTTP(S) GET、UTF-8、单页目录与单页正文；每本最多 5,000 个有效章节，超限明确拒绝而不静默截断。
- 精确的 `{{key}}`、`{{page}}`、`{{baseUrl}}`，相对 URL；模板展开、详情、目录、正文和重定向在请求前都必须与声明书源 **同源**。
- `enabled` 省略时默认启用，提供时必须是 JSON 布尔值。
- 超时、响应大小、DOM 深度与节点数限制；不执行远程代码。

JavaScript、XPath、JSONPath、旧式链式规则、正则后处理、动态登录和自动翻页不受支持。复杂来源会报告具体字段错误。Web 必须遵守来源的 CORS；不通过公共代理或关闭浏览器安全机制绕过。

完整规范和上游依据见 [docs/BOOK_SOURCES.md](docs/BOOK_SOURCES.md)。

### 受控书源示例

[examples/book-source.json](examples/book-source.json) 是**本地验收示例**，不是线上书库。启动它对应的服务器：

```bash
python -I tool/source_fixture_server.py --port 8766
```

然后在“书源”中导入这个 JSON，在“发现”中搜索“月下”。示例正文为本项目原创测试内容，只用于验证真实 HTTP 流程；服务器只监听本机地址，并仅向本地应用的 4173 / 5173 端口开放跨域。Claude 预览配置中的 `read-pilot-source-fixture` 也可运行它。

## 数据与隐私

- 不需要账号，不发送遥测，也没有自建后端。
- 原生端使用应用数据目录中的 Sembast 数据库；Web 使用 IndexedDB `read-pilot-v1`。
- Web 数据绑定当前浏览器及站点来源（协议、域名和端口）；切换 `localhost` / `127.0.0.1` 或开发端口不会共享书架。
- 阅读进度、笔记、书源和已获取正文留在当前设备。
- 已缓存的章节在书源离线后仍可阅读；未下载的章节不会假装已缓存。
- 清理应用/站点数据会删除阅读数据。当前没有备份导出或跨设备同步，请保留重要 TXT 原文件。
- 只导入你有权使用的内容与来源；不要在来源地址中放账号、密码或令牌。

## 目录

```text
lib/
  domain/          书籍、章节、位置、笔记、设置与书源
  data/            Sembast 持久层、平台数据库与公版目录
  services/        TXT 解码/分章、书源校验与受限 HTTP/CSS 引擎
  application/     状态协调、持久化操作与章节缓存
  ui/              书架、发现、书源、个人页、阅读器与共用组件
assets/
  books/           明确标注来源的公版节选
  fonts/           Noto Sans SC 及 SIL OFL 许可证
examples/          可导入的受控书源示例
test/              领域、导入、持久化、书源、状态和组件回归测试
tool/              本地 HTTP 验收服务
```

## 设计、进度与许可

- [设计说明](docs/superpowers/specs/2026-10-28-read-pilot-design.md)
- [实施计划](docs/superpowers/plans/2026-10-28-read-pilot.md)
- [视觉方向](docs/VISUAL_DESIGN.md)
- [实际验证记录](docs/VERIFICATION.md)
- [实施进度](docs/PROGRESS.md)
- [项目规范入口](fp-docs/manifest.md) / [Flutter/Dart 项目规则](fp-docs/settings/code-standards.md)
- [原始代码 MIT 许可](LICENSE) / [字体、样本文字及参考项目说明](THIRD_PARTY_NOTICES.md)

公版书籍均为节选或原创选编，不冒充全本，不包含现代译注。字体使用完整 Noto Sans SC，并附 OFL；图标与书封为原创。Legado-with-MD3 为 GPL-3.0；如后续复制或移植其实现，必须重新评估 GPL 的分发要求，不能沿用当前“独立实现”的声明。
