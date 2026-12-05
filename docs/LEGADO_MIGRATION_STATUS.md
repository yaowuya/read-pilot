# Legado 行为迁移状态（2026-11-02）

研究基线：[`HapeLee/legado-with-MD3@b21025d3769ec9c4028514914f3c555a1ba284b8`](https://github.com/HapeLee/legado-with-MD3/tree/b21025d3769ec9c4028514914f3c555a1ba284b8)。这里只参考公开的用户行为与格式，应用仍以 Dart/Flutter 独立实现；不得复制或逐行翻译 GPL-3.0 的 Kotlin 源码。导入格式、运行能力、平台许可与真实验证分别见 [兼容矩阵](SOURCE_COMPATIBILITY.md)。

## 已有能力，不重复迁移

- 声明式书源导入、发现、跨源搜索、详情/目录/正文、有界分页和 Android 限定脚本沙箱；Web 保持 CORS 与禁执行来源脚本。
- 手动换源、封面获取与刷新、章节缓存、书签笔记、左右分页、纵向滚动、两字首行缩进、目录倒序、段距、字重及纸张主题。
- 真实双源切换的历史验收仍 **BLOCKED**：2026-11-02 对用户提供合集的有界真实搜索没有得到第二个同名候选；在导入上限提升到 100 MiB 后，另一个 URL 仍发生网络连接失败，未绕过安全限制。

## 2026-11-08 界面重构后的迁移状态

按 `docs/阅读助手_完整设计稿.html` 重排界面时，只改外观与入口，没有新增或削减书源能力：发现页的 `exploreUrl` 分类格子在书源层原样保留（点书源行进分类层），换源面板仍是 16 并发搜索 + 10 天候选缓存 + 作者过滤 + 字数排序 + 置顶/置底/停用/删除，书源管理页保留导入、分组筛选、多选编辑、校验与状态写回。搜索页新增「精确搜索」与分组/书源范围面板，二者都只过滤本地已有的搜索结果集合，不改变 `searchSources` 的抓取范围。

## 2026-11-09 阅读页排版与工具栏收尾

- 阅读页排版器 `ReaderPaginator`/`ReaderParagraph` 增加 `indent` 标记（首段不缩进），只影响展示层排版；正文内容、章节定位与恢复锚点不变。
- 夜间配色按设计稿调整为 `#202225`/`#C3C0B8`（`ReaderPalette` 展示层常量，`ReaderSettings` 存储 schema 不变）。
- 阅读工具顶栏收敛（返回/书签/更多），书内查找、本书笔记、主题切换改为菜单项；书源能力（搜索/换源/目录/设置）入口全部保留。

## 当前迁移阶段（2026-11-02）

书源 URL、文本和文件经过校验后在内存中生成预览，用户明确选择子集后通过 `selectedSourceIds` 事务提交。订阅地址沿用这一手动预览流程。安全边界排除 Cookie/WebView、自动拉取与安装远程规则、代理绕过、DRM 绕过和未受限的来源代码执行。

### 当前书源验证记录

- 用户提供的 `yiove` 合集经应用安全导入器接受 11 条来源定义（27,046 字节）；在两轮最多 4 条、随后最多 3 条额外来源的受限搜索中，来源响应不稳定，未形成同名换源候选。
- 用户提供的 `yckceo` 1325 URL 会重定向至大型 CDN 响应；导入上限提升到 100 MiB 后，应用仍在当前网络环境报告连接失败。没有改用重定向地址、代理、Cookie 或安全绕过来导入。
- 包括预览选择在内的来源导入、解析、请求规划、传输、来源管理、候选展示和换源相关确定性回归 143 项全部通过。MuMu 当前未连接，因而本批没有新的原生设备网络验收。

## 本批新增的安全闭环

| 能力 | 当前实现与边界 | 上游行为参考 | 验证状态 |
| --- | --- | --- | --- |
| 书内查找 | 只搜索本地/已缓存正文；按段落展示章节与高亮片段，点选保留章节/段落锚点。单次最多 100 个命中、4 MiB 已缓存文本、100 个查询代码单元；越界明确标识，绝不暗中下载未缓存章节。 | [SearchContentScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/searchContent/SearchContentScreen.kt) | 服务、弹层与阅读跳转测试通过；浏览器已显示入口和缓存覆盖说明，自动输入未能证明命中交互。 |
| 主动有限缓存 | 仅对已加入书架的远程书籍，从当前位置明确选择 1–5 个连续章节，顺序获取；可停止后续章节，已成功缓存的结果保留，失败显示并可重试同一小范围。旧读者与缓存共用章节 Future，停止不会中断正在阅读的请求。 | [DownloadSheet](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/sheet/DownloadSheet.kt) | 控制器、组件、详情及预取消/进度取消测试通过；没有运行真实批量下载。 |
| 自定义书架分组 | 以独立记录维护 `Book.id` 归属，一本书可加入多个分组；最多 32 组、名称最多 24 个字符。重命名和删组不修改书籍/进度/笔记，移出书架时在同一事务清除归属。有分组时书架首层是分组卡片（组内前四本拼 2×2 封面墙 + 右上角「在读 N」），点「全部书籍」或某张卡才进书籍网格；没有分组时直接是平铺网格。 | [GroupManageSheet](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/main/bookshelf/GroupManageSheet.kt) | 持久化、删组、归属共 3 项、卡片层与排序共 5 项聚焦测试通过；MuMu 安卓 15 上逐屏确认卡片层、组内层、排序、搜索与列表切换。 |
| 有界缓存清理 | 仅已加入书架的远程书，在书籍详情逐章选择 1–5 个已缓存章节并二次确认。事务内复核来源、目录、最新阅读位置和书签；当前控制器正在下载的章节不可清理。失效选择自动撤销，确认期间变更需要重新确认；不自动删除本地书籍正文。 | [BookCacheManageScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/cache/manage/BookCacheManageScreen.kt) | 仓储、控制器与弹层共 13 项聚焦测试通过；只对合成书籍执行清理，真实书源与新版原生界面未验收。 |
| 按书正文替换 | 每本书最多 10 条有序规则，支持创建、编辑、启停、排序、预览和确认删除；只按字面匹配并作用于阅读显示，不重写缓存、进度或笔记引文。分页依据显示文本测量，规则热更新恢复段落锚点；单段最多 131072、整章最多 2097152 个 UTF-16 代码单元，超出整章预算则使用原文。书内查找仍搜索原文。 | [ReplaceRuleScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/replace/ReplaceRuleScreen.kt) | 字面量、整章预算、持久化、阅读锚点、窄屏按钮和原文搜索提示的测试通过；Web 已展示入口和弹层，按钮前的实际间距约 20px。浏览器实际编辑与原生设备尚未验收，不承诺上游正则功能等价。 |
| 本地备份与恢复 | 保留版本 1 的 10 MiB 明文 JSON 兼容导出；用户可显式选择密码加密封套，使用 16 字节随机盐、PBKDF2-HMAC-SHA256（210,000 次）派生 256 位密钥和 AES-256-GCM 认证加密。密码不保存、不上传、遗失后无法恢复；错误密码或篡改只显示验证失败。两种备份都只导出本地书籍、对应笔记、分组、显示规则和阅读设置，排除网络书籍、书源定义、远程缓存、段落标注与可能带凭据的链接。导入先预览，默认只增加新书、同名分组归入新书，阅读设置需单独勾选；事务失败整批回滚。 | [BackupRestoreOptionSheets](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/config/backupConfig/BackupRestoreOptionSheets.kt) | 加密编解码回归覆盖随机盐/nonce、正确密码还原、错误密码与篡改拒绝；面板回归覆盖二次密码确认、密文无正文和密码导入预览。Web 已显示加密导出与密码对话框；真实浏览器文件保存/选择仍不伪造。 |
| 本地 EPUB 导入 | 仅支持标准本地 EPUB 的 `container.xml`、OPF manifest/spine 与 XHTML 正文；压缩包 20 MiB、条目 2048、单条目 4 MiB、声明解压总量 50 MiB、正文 20 MiB。ZIP CRC 与受限输出流必须通过；加密/DRM 标记、DTD/entity、路径穿越、脚本、远程资源、图片与音频均不导入或执行。 | [Upstream README](https://github.com/HapeLee/legado-with-MD3/tree/b21025d3769ec9c4028514914f3c555a1ba284b8) | 合成 EPUB 测试覆盖标准 spine、路径、DTD、DRM 标记、资源上限与文件分派；Web 已显示 TXT/EPUB 导入提示，真实文件选择器与原生设备未验收。 |
| 有限批量本地导入 | 用户一次明确选择 1–5 个 TXT/EPUB；总字节数最多 32 MiB。所有文件先解析与校验，随后经一次书架事务写入；任一文件无效时不持久化同批已解析文件。TXT 与 EPUB 使用共享的单调本地 ID，避免同一时钟刻度下的碰撞。没有目录选择、递归扫描、后台导入、广泛存储权限或归档格式扩展。 | [ImportBookScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/import/local/ImportBookScreen.kt) | 新增控制器与手机书架 Widget 回归覆盖无效批次零写入、双文件 ID 唯一、原子持久化和合并成功提示；Web 手机预览显示“批量导入 TXT 或 EPUB”，没有控制台或网络错误。真实选择器仍不在浏览器中伪造。 |
| 有界书源健康检查 | 用户从已保存书源显式打开面板，再点击“开始检查”。先清掉上一次结论（失效分组与 `// Error:` 备注），再依次检查搜索、发现、详情与目录、正文；任一入口失败即停止后续阶段。搜索、发现、详情与目录、正文四个阶段可分别开关，至少保留搜索或发现之一；整轮共用一份超时预算（默认 180 秒，可选 60/180/300），而不是每阶段各给一份。结论写回书源而非只显示一次：`respondTime` 记录整轮耗时（超时记“预算 + 已用时间”，让死源排到列表末尾），失效原因写进 `bookSourceGroup`，失败详情以 `// Error:` 前缀写进 `bookSourceComment`；用户取消的一轮不写回。仍不保留正文、请求头、URL 响应、Cookie 或诊断历史，也不重试或后台监控。 | [CheckSourceBottomSheet](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/source/manage/CheckSourceBottomSheet.kt)、[BookSourceCheckRepository](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/data/repository/BookSourceCheckRepository.kt) | 控制器回归覆盖四阶段结论、失败即停、超时记“预算 + 已用时间”、取消不覆盖上次结论、开关持久化与“至少开一个入口”；书源分组/备注回归覆盖标签增删、`// Error:` 前缀清理与 `respondTime` 往返；限速器回归覆盖解析、串行放行、按源隔离与声明变更；手机书源页 Widget 测试覆盖显式入口、启动前不发起请求、结论文案与标签展示。未对真实外部书源执行检查。 |
| 书源导入预览与选择 | 文本、文件或 URL 先经既有 100 MiB、10,000 来源、64 层 JSON、URL/重定向/内容类型检查，检查阶段仅保存在内存。用户可在受限列表中全选、清空或逐条选择；空选择不能提交，选中子集通过 `selectedSourceIds` 一次原子写入。不会显示响应正文、请求头或 Cookie，也不会在预览阶段执行来源规则。 | [ImportBookScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/import/local/ImportBookScreen.kt) | 来源界面回归覆盖预览零写入、默认全选、子集提交、准备阶段取消、保存阶段不可取消和失败保留预览；144 项来源管理/解析/换源回归全部通过。Web 真实显示“检查并预览”入口与输入校验错误态；浏览器自动文本注入未作为预览提交证据。 |
| 有界自动翻页 | 仅在分页阅读中由用户从阅读设置选择 5/10/20 秒每页。定时器不持久化，不自动标记读完；到最后一页、切换滚动阅读、读者离开、应用非前台或章节加载失败时停止。没有后台服务、悬浮窗、内容上传或跨设备状态。 | [AutoReadSheet](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/sheet/AutoReadSheet.kt) | Widget 回归覆盖显式启动后推进一页、明确停止与非前台停止；34 条读者恢复/布局回归通过。Web 预览显示设置入口和三档对话框；预览转入非前台后自动停止，且无控制台、网络或服务端错误。 |
| 本地排版预设 | 在既有阅读设置中提供舒缓（24 px / 2.1 / 28 px）、均衡（22 px / 1.9 / 20 px）和紧凑（20 px / 1.6 / 10 px）三种组合。只写入已有的字号、行距与段距字段，保留用户当前主题、翻页方式和加粗偏好；没有动态系统颜色、外部主题包、账号或设备颜色数据。 | [ReadStyleDelegate](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/ReadStyleDelegate.kt) | 组件回归覆盖舒缓预设保存且不重置主题/流式阅读/加粗；Web 实际选择后显示 24 px、2.1 倍行距与 28 px 段距，控制台、网络与服务端无错误。 |
| 有界本地阅读配色 | 在既有纸张、明亮、夜间之上增加青苔与晨雾两种经审查的固定配色；背景、正文、弱化文本和错误提示都从单一不可变调色板解析。选择仅更新已有 `ReaderSettings.theme`，命名样式预设自动携带该值；切到夜间再切回会恢复最近的日间配色，不重排正文、不移动阅读锚点。所有色值随应用发布，未提供任意 HEX/RGB 输入、动态 Monet、设备颜色、外部主题包或同步。 | [ThemeConfigScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/config/themeConfig/ThemeConfigScreen.kt) | 调色板、设置 JSON、偏好组件、窄屏换行、样式预设和读者锚点回归通过；Web 真实打开读者设置选择“青苔”，读者画面切换为浅绿配色，375×812 手机视口显示五个可访问配色芯片，控制台和网络失败记录为空。 |
| 命名本地样式预设 | 用户可把当前完整阅读设置保存为最多 10 组仅本机预设；名称会压缩空白，限 1–24 个字符且不允许忽略大小写后的重名。应用预设时恢复主题、翻页方式、字号、行距、段距和字重；删除需明确确认，不会改写当前设置。预设不进入 v1 备份、不上传、不同步，也不引入动态颜色或外部主题包。 | [ReadStyleDelegate](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/ReadStyleDelegate.kt) | 仓储回归覆盖持久化、名称规范化、重名拒绝、备份排除和删除；组件回归覆盖保存与恢复完整主题/流式阅读设置。Web 预览显示“我的预设 / 保存当前”，无控制台、网络或服务端错误。 |
| Android 设备朗读 | 仅 Android 设备使用 `TextToSpeech` 系统通道；从当前显示段落读取，单次最多 8,000 个字符。只请求设备已安装的简体中文语音，不上传正文、不调用云端 API、不使用悬浮窗或后台服务；跳章、离开读者、应用非前台时停止。Web 与其它平台明确显示不可用。 | [TTSReadAloudService](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/service/TTSReadAloudService.kt) | 状态机与读者 Widget 回归覆盖开始、停止、迟到完成回调和不支持平台；Android debug 成功编译原生 `TextToSpeech` 通道。Web 预览显示“当前平台不支持本机朗读”且无启动按钮、控制台或网络错误；未在真实设备语音引擎上试听。 |
| 有界段落标注 | 用户从阅读设置明确选择当前显示段落，选取琥珀/薄荷/浅蓝之一与可选 240 字符备注。每书最多 100 条；记录绑定书籍来源、章节、段落和原文指纹，来源、章节或正文变化后不再渲染。标注不改写正文、进度或书签，默认不包含在 v1 本地备份，也不上传、同步或执行规则。 | [MarkingDelegate](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/MarkingDelegate.kt)、[MarkingSheet](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/sheet/MarkingSheet.kt) | 仓储回归覆盖持久化、正文指纹失效、删书清理和备份排除；读者 Widget 覆盖当前段落保存。Web 真实读者流程创建薄荷标注后，可访问结构显示“段落标注”。 |
| 本地段落标注管理 | 从阅读设置打开当前书的管理表，以“全部 / 可跳转 / 已失效”临时筛选查看本机标注。每次打开和跳转都会重新核对书籍、来源、章节、段落索引与原文指纹；只有有效项可调用既有段落跳转，失效项明确禁用跳转且可经二次确认删除。删除只清除本机标注和备注，不修改正文、书签、进度、书源、备份或同步状态。 | [MarkingSelectionMenu](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/MarkingSelectionMenu.kt) | 控制器回归覆盖有效位置解析和正文变化后的拒跳转；组件回归覆盖有效打开、失效筛选与确认删除；读者 Widget 覆盖设置入口和安全回跳。Web 已真实呈现管理表、三种筛选、段落预览与回跳/删除控件；同一浏览器会话还记录到既有外部书源 URL 的 CORS 失败，未归因于本机标注管理。 |
| 有界单段文字选区标注 | 仅在上下滚动且未启用正文显示替换时，用户可选择单一原始段落中恰好出现一次的 1–240 字片段并添加本机标注。记录继续绑定书籍来源、章节、段落和原文指纹；取消选择、切换翻页方式、切换章节或换源后会丢弃临时选区。来源、章节、正文或片段唯一性变化时，旧选区不会高亮或跳转；同段不重叠选区可并存。跨段、重复文本、显示替换后的文字、同步、导出和来源端写入均不支持。 | [MarkingSelectionMenu](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/MarkingSelectionMenu.kt) | 数据与 Widget 聚焦回归覆盖唯一性、重叠拒绝、来源/正文失效、取消选择、翻页方式、正文替换、章节切换、精确高亮和管理页删除；全量验证与最终包检查见文末。 |
| 本地阅读足迹 | 在当前设备最多保留 200 条“打开章节 / 切换章节 / 读完一本书”里程碑；同书、同章、同类型 30 秒内去重。打开时同时复核书籍 ID、来源 ID、章节序号和章节 ID，换源或目录变更后的旧记录明确拒绝跳转；删书时同一事务删除对应足迹。足迹页可临时按事件类型和书籍筛选；筛选不写入活动、设置、备份或同步，离开页面即丢弃。活动日志不进入 v1 本地备份，避免在离线迁移文件中扩张个人阅读时间线。 | [ReadRecordOverviewScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/readRecord/ReadRecordOverviewScreen.kt) | 仓储持久化、去重、200 条上限、删书清理、来源/章节失配拒跳转、读者里程碑及备份排除测试通过；新增 Widget 回归覆盖事件/书籍筛选不会改写活动。Web 以真实本地阅读生成一条足迹，切换“阅读章节”验证空结果后恢复“全部事件”；无控制台、网络或服务端错误。 |
| 启动图标 | 以用户目录已提供的最终蓝书/透明羽毛 PNG 为主图，保留项目几何实验稿；生成 42 个 Web/Android/iOS/Windows 目标。 | 用户提供的本机图标包，与 Legado 代码无关 | 18 项 Python 测试、42 个目标检查及交付包 47 项哈希核对通过；Web release、Android debug/release 构建通过且包内主图与应用图标已核验。release 使用 Android Debug 证书，不是商店签名包。 |

完整 Flutter 串行测试 424 项通过、静态分析无问题，Web 生产构建使用本地 Flutter 运行时资源并以退出码 0 完成。窄屏预览确认分页阅读设置显示“切换到上下滚动后可选择文字”，且浏览器控制台和网络失败记录为空；Flutter Widget 回归覆盖真实选择回调、保存和精确高亮，不把不可靠的浏览器自动拖选伪称为手势证据。最终 Android release 为 `artifacts/releases/read-pilot-0.1.0-bounded-text-selection-release-debug-signed.apk`（SHA-256 `31165d5d5af2abcb23f9a3bb1e3351f8f252aef9d033bcb076d82daaddef74ec`），已核验 APK v2 签名、包名 `dev.readpilot.read_pilot`、版本 `0.1.0`、minSdk 24、targetSdk 36、ZIP CRC 与内置 `icon-master.png` 字节（SHA-256 `62d7e501bc27ec39a04f4a4e3c786fe878187d498727ed52dbfc75bc03790cfa`）均匹配；该包仍使用 Android Debug 证书，尚未安装到原生设备。

启动时**不自动**按连续空格重写已有章节；现有未提交的旧缓存整理只有在内部明确请求标记存在时才运行。单靠空白无法证明原始段落边界，自动整理可能移动进度与书签。需要用户可预览、可撤销的重排操作时，再单独设计 UI 和备份路径。

## 2026-11-05 增量：发现页、书源管理、换源与源加载

这一轮把四个此前只有“能用”的面向按上游行为重做，全部仍是独立实现，没有复制 Kotlin 源码：

- **发现页**：按 `ExploreMainRoute` 的两种模式重写。浏览模式每个书源一块卡片，列出它自己声明的发现分类；内容模式是书源 + 分类 pager，并记住上次的书源与分类（对应 `PreferKey.exploreMainSourceUrl` / `exploreMainKind`）。`exploreUrl` 完整支持 `ExploreKind` 的 JSON 数组与 `title::url` 两种写法，以及 `url` / `text` / `button` / `toggle` / `select` 五种类型；表单取值写进该源自己的 InfoMap 并作为请求变量，取代上游在 `{{...}}` 里跑 JS 的做法。脚本生成的 `exploreUrl` 明确提示无法加载，而不是静默变成空列表。原来的搜索能力移到顶栏搜索面板，选定书源时只搜那一条源。
- **书源管理**：行内状态、分组 chip、备注、启用开关、编辑、检查、溢出菜单（置顶 / 开关发现 / 查看规则 / 复制 JSON / 删除）；按名称 + URL + 分组搜索；多选后可批量启用、停用、删除与导出。新增编辑面板（七个分节 + 原始 JSON 高级模式），未知的 Legado 字段通过 raw map 原样保留。`bookSourceGroup` / `customOrder` / `enabledExplore` / `bookSourceComment` 现在都有真实语义，置顶用 `min(customOrder) - 1`。
- **换源搜索**：候选过滤改为 `fName == name && (!checkAuthor || fAuthor.contains(author))`，作者按包含匹配；新增“只保留同一作者”和“按字数排序”两个开关（后者对应上游在 `loadWordCount` 打开时的比较器），开关写回后重新搜索而非只重排现有列表。
- **源加载处理逻辑**：新增按书源 `concurrentRate` 的限速器，额度按 `bookSourceUrl` 在搜索、发现、封面、目录、正文之间共用；跨源搜索并发上限从 4 提到 16（对齐 `threadCount`）。书源校验按 `BookSourceCheckRepository.checkSource` 重排为“先清旧结论 → 搜索 → 发现 → 详情与目录 → 正文”，任一入口失败即停止后续阶段，结论写回 `respondTime` / 分组标签 / `// Error:` 备注，取消的一轮不写回，整轮共用一份 180 秒预算。

| 能力 | 当前实现与边界 | 上游行为参考 | 验证状态 |
| --- | --- | --- | --- |
| 发现页两模式 | 书源卡片列出各自的 `ExploreKind`；内容模式为书源 + 分类 pager，记住选择。无脚本引擎，`button` 类只说明需要在支持脚本的客户端执行。 | [ExploreMainRoute.kt](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/feature/explore/ExploreMainRoute.kt)、[ExploreKind.kt](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/data/entities/rule/ExploreKind.kt) | 13 项发现页 Widget 回归通过（两种模式、分组筛选、表单取值落库、脚本型规则提示、搜索面板）。 |
| 书源管理与编辑面板 | 搜索 / 分组筛选 / 多选批量操作 / 置顶 / 导出到剪贴板 / 七分节编辑 + 原始 JSON 高级模式。 | [BookSourceViewModel.kt](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/source/manage/BookSourceViewModel.kt) | 书源页 18 项 Widget 回归与编辑面板 9 项回归通过。 |
| 换源作者过滤与字数排序 | 默认关闭作者过滤（与上游默认一致）；打开后重新搜索，因为过滤发生在收集候选阶段。 | [ChangeSourceSearchUseCase.kt](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/domain/usecase/ChangeSourceSearchUseCase.kt) | 控制器与换源面板回归覆盖过滤生效、字数排序与设置持久化。 |
| 并发率限速 | 按 `bookSourceUrl` 分量，`次数/毫秒` 或单数字；未声明或 `0` 不限速。 | [ConcurrentRateLimiter.kt](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/help/ConcurrentRateLimiter.kt) | 限速器回归覆盖解析、串行放行、按源隔离与声明变更。 |

### 真机验证（MuMu 安卓 15，1399 个真实书源）

在模拟器上逐页走查后修掉六处偏差，均已带回归测试：

1. 发现页分类格子按屏宽取 span，手机上默认 span 等于整行，格子被拉成通栏 —— 上游 `ExploreViewModel.kt:312` 与 `ExploreKindSelectSheet.kt:85` 都把每行上限写死 6，改为固定 6。
2. 书源页的分组筛选行混入 `搜索链接规则为空`、`校验超时` 这类健康标签（书源行内已过滤，两个入口不一致）—— 过滤挪到 `AppController.sourceGroups`。
3. 选择器引擎不支持的 CSS（`package:html` 会抛 `UnimplementedError` 而非 `FormatException`）被当成「网站失效」写回书源 —— `_querySelectorAll` 同时吞掉 `Exception` 与 `Error`，交回 fallback 分支机制。
4. 写回 `bookSourceComment` 的 `// Error:` 备注里阶段名是英文 enum 名 —— 收进 `SourceHealthStage.label`，与面板共用同一份中文。
5. 分组筛选把 79 个分组平铺成 chips，占掉十行屏幕 —— 按上游 `BookSourceScreen.kt:448` 的 `showGroupFilterSheet` 改成顶栏按钮 + 面板。
6. 换源候选行的源级操作（置顶 / 置底 / 停用 / 删除）补齐。

仍在真机验证范围之外：换源的停用与删除确认、内容模式翻页、`text` / `toggle` / `select` 类分类的实际交互、真实外部书源的整轮校验结论。

## 2026-12-05 增量：换源、书源管理与规则处理

以下是开发工作区的行为，不代表已发布版本或真实书源逐项验收。

| 领域 | 已接入 | 与 Legado 仍有差异 |
| --- | --- | --- |
| 换源 | 支持整本换源、只替换本章、保留原书并另存新源。按作者配置筛选候选；章节映射避开无链接分卷。「同分组／仅在线」在发请求前选源，刷新沿用当前范围。 | 受限搜索不覆盖全量候选缓存，输入关键词筛选仍只过滤已返回的结果。 |
| 书源管理 | 支持排序、上移下移、置顶置底、所选书源校验和自定义校验词。手动顺序的未筛选列表可拖动手柄，松手后只更新顺序。调试可独立选发现分类，并接着读目录和正文；停止或关闭后丢弃迟到结果。 | 按域名分组、筛选、多选或其他排序方式下不显示拖拽手柄。调试限当前引擎可执行的规则；媒体源仍不参与文字搜索、换源或校验。 |
| 搜索、发现、详情 | 支持多条搜索地址、链接筛选 `bookUrlPattern`、详情范围 `init` 的声明式子集及 `canReName`。书籍可显示多项分类、字数、最新章和来源提供的更新时间文字。 | 详情或搜索的 `updateTime` 是 read-pilot 对保留字段的扩展，不等同于上游书架用于排序的时间戳。 |
| 目录、正文 | 目录支持 `+`／`-` 顺序、分卷、付费与已购标记及章节更新时间。`nextTocUrl` 和 `nextContentUrl` 支持首屏多链接，按规则顺序去重读取；单链接仍逐页跟进。正文过滤指向下一章的链接以及重定向后的下一章内容。 | 多链接按现有同源检查、限速与分页上限顺序执行，不扩大网络权限。已购标记只显示来源提供的状态，不执行付款或解锁。 |
| 脚本 | 纯 `jsLib`、部分请求和规则后处理、目录标题 `formatJs` 使用现有 Android 沙箱。 | WebView、宿主调用、登录、Cookie 状态和放宽 TLS 仍在兼容范围之外。 |

本轮相关 Flutter 回归 547 项通过、2 项跳过，静态分析和 Web 构建通过。使用合成书源在 Web 预览确认拖拽手柄可见，并从调试面板切换发现分类；未向真实书源发请求，也未做 Android 真机验收。上轮全量回归的 8 处失败均可在改动前的分支提交上复现：目录字体断言、缓存窗口、阅读规则刷新和启动测试（其中一处超时）。

## 2026-12-05 增量：首次匹配与全局替换规则

- **首次匹配**支持字段 `选择器##表达式##替换###` 和整章 `replaceRegex` 的尾部 `###`。规则只保留首个匹配片段并在其中执行替换，无匹配返回空。沿用正则校验以及输入、输出和匹配次数上限。
- **章名与正文替换**在「我的 → 设置 → 全局替换规则」管理，最多 10 条本机替换规则，可独立选择章名和正文，并调整分组、启停和顺序。全局正文规则先于本书规则，两类显示替换都受正文净化开关控制。分页、滚动阅读和目录显示替换后的章名，结果为空时保留替换前的章名。章节身份、缓存、书签和进度仍使用原始数据。
- **适用范围**可选原有完整匹配或 Legado 兼容匹配。兼容模式按上游 `LIKE` 查询判断范围文本是否包含书名或书源地址，`%` 和 `_` 在参与比较的书名或书源地址中按通配符处理。已有规则沿用完整匹配。留空适用全部书籍，排除范围优先。
- **本地导入**可选择 UTF-8 JSON 文件或粘贴 JSON，先查看规则、启停状态、适用范围和跳过数，再勾选确认。默认预览明确声明 `isRegex: false` 的字面规则。开启「包含正则规则」后，可逐条选择兼容的正则规则。按 `order` 或 `sortOrder` 排序，同序号按文件原顺序。每次最多解析 128 KiB、100 项，确认后按可用名额原子追加并分配新 ID。全局规则保存在本机，v1 备份暂未包含这项设置。
- **验证**覆盖本地导入、范围匹配、分页与滚动章名刷新和目录筛选。47 项专项测试通过，已在分支基线失败的旧规则重载用例另计。书源与阅读相关回归共 634 项通过，另有 5 项基线失败，涉及 3 个目录字体断言、缓存窗口和旧规则重载。静态分析和 Web 构建通过。375 像素宽的 Web 预览验证了合成文件的选择、正则跳过、勾选和取消，确认保存由 Flutter 测试覆盖。本轮未对 Android 真机或真实书源新增验收结果。

## 2026-12-05 增量：书源校验计划与诊断

参考版本把用户启动的批量校验交给 Android 前台服务，在当前任务中展示进度和停止入口。调试器按会话展示解析前的响应。read-pilot 把批量校验交给应用控制器，并补充本机计划、瞬时故障重试和跨源历史。 [上游校验服务](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/service/BookSourceCheckService.kt) · [上游调试会话](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/model/Debug.kt)

- **批量与定时校验**。手动批次保留筛选或选中的来源范围，离开书源管理页后仍可在应用内运行，可查看进度并停止。「校验计划与记录」默认关闭定时校验，可选择每 6 小时或每天运行。应用运行期间每轮最多轮换 16 条启用的文字书源，最多并行 4 条，保留各源限速。应用重开或恢复后，已到期的计划只补一轮。定时校验依赖应用进程运行。
- **瞬时故障重试**。开启「网络波动时重试」后，每次校验对短暂失败的 GET 或 HEAD 最多重试一次，等待时仍受原限速、校验总时限和停止信号约束。POST、HTTP 429 和带 `Retry-After` 的响应由后续校验处理。Web 对 HTTP 503 同样等待后续校验，因为跨域响应可能隐藏 `Retry-After`。
- **跨源诊断历史**。本机保留最近 100 条结论，显示来源、检查时间和方式、状态、首个失败阶段、耗时与重试次数。书源状态与对应记录在一次事务里提交。校验期间编辑、停用或删除来源时，旧检查随之取消，避免写回过时结果。
- **请求和响应调试**。书源调试的每次操作最多展示 16 次 HTTP 请求，含重定向中的请求。展示方法、去掉查询和片段的地址、状态、媒体类型、长度和耗时。成功解码的响应可展开最多 2,048 个 UTF-16 代码单元的解析前文本。响应预览保留在调试会话内，持久化历史只保存校验结论。

**验证**。76 项专项测试通过，覆盖恢复计划、跨控制器停用、并发导入后的结论显示、历史上限、重试和中止。书源解析、管理和换源相关回归共 511 项通过、2 项跳过。静态分析与 Web 构建通过。375 像素宽的 Web 预览打开了校验计划与记录，并用合成响应验证 HTTP 状态、媒体类型与解析前文本。此次没有新增 Android 真机或真实书源验收。

## 2026-12-05 增量：本地替换规则、变量作用域与订阅定义

- **本地正则替换**。全局替换的本地 JSON 预览可以开启「包含正则规则」，再逐条勾选。这一选项默认关闭。兼容规则可使用字符类、编号捕获组和一次基础重复，最大有界重复为 32 次。无界重复需在锚定行首的模式中使用，或位于模式末尾。支持 `$0` 到 `$9` 的有效捕获引用。复杂分支、组重复、断言组和无效表达式会计入跳过数量。单条规则的执行沿用匹配次数与输出限制，正则只处理最多 4,096 个 UTF-16 代码单元的输入。 [上游正文替换](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/help/book/ContentProcessor.kt#L287)

- **来源变量**。Legado 的声明式 `@put` 和 `@get` 按当前章节、书籍、规则对象或书源查找。应用级脚本缓存是独立宿主接口。read-pilot 的搜索、发现、单独刷新详情、详情连目录和正文各入口创建独立的有界会话。一次解析中的字段和分页共用会话，并发的另一个解析拿到自己的会话。单独作为字段规则的 `@get:{key}` 返回存储的文本。 [上游变量查找](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/model/analyzeRule/AnalyzeRule.kt#L801)

- **订阅定义**。从「书源管理 → 筛选与管理 → 订阅定义」预览本地 `sourceSub.json` 文件或粘贴的内容。确认后保留上游定义的七个字段，同一 ID 更新已有定义，按 `customOrder` 显示。订阅地址和 `autoUpdate` 是本机元数据。每次输入最多 1 MiB、JSON 深度 64，本机最多 200 条定义。Web 在 ID 或更新时间超出可精确保留的整数范围时会提示。 [上游备份恢复](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/help/storage/Restore.kt#L224) · [上游定义排序](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/data/dao/RuleSubDao.kt#L10)

书源和阅读规则相关回归 590 项通过、2 项跳过。旧规则重载用例在分支基线上已失败，本轮选测时另行排除。静态分析和 Web 构建通过。375 像素宽的 Web 预览验证了正则规则的手动勾选与跳过统计，也验证了本地 `sourceSub.json` 的字段预览，样例订阅地址产生 0 条网络请求。保存、按 ID 更新和并发变量隔离由 Flutter 测试覆盖。本轮没有新增 Android 真机或真实书源验收。

## 2026-12-05 增量：手动获取订阅内容

- 在「订阅定义」对已保存的条目点「手动获取」。应用用既有 URL 导入校验下载订阅 JSON，检查地址、重定向、响应类型、时限和体积。取消获取或关闭面板会中止请求。 [上游订阅入口](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/rss/subscription/RuleSubScreen.kt#L73)
- 类型 `0` 使用书源预览，类型 `1` 使用 RSS 源预览，类型 `2` 使用全局替换规则预览。类型 `3` 按首个 JSON 对象的 `bookSourceUrl`、`sourceUrl` 或 `pattern` 识别这三种类型。自动识别沿用上游字段优先级。各预览都需选择并确认后持久化。 [上游格式识别](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/association/BaseAssociationViewModel.kt#L17)
- RSS 源保存地址、名称、分组、说明和顺序。相同地址更新本机条目，同域不同路径或查询的订阅分别保存。用户可从「订阅 → 已保存的订阅」选取地址，再点「读取」加载标准 RSS 或 Atom。完整 Legado RSS 自定义抓取规则、其他自动识别格式和后台订阅更新仍在兼容范围之外。`autoUpdate` 与 `update` 保留原始值。

**验证**。书源与规则相关 Flutter 回归 649 项通过、2 项跳过，覆盖三种类型与自动识别、显式触发、预览不写库、按勾选项提交，以及读取 HTTP 响应体期间的取消与超时。静态分析和 Web 构建通过。375 像素宽的 Web 预览使用合成响应验证：保存订阅定义时 0 次请求，点「手动获取」后 1 次 GET，直接打开替换规则预览，可以开启并勾选正则规则再取消。RSS 预览验证了确认保存、从订阅列表选地址不联网、点「读取」后显示标准 RSS 条目。没有请求真实订阅地址，也没有增加 Android 真机验证。

全量回归发现全局替换规则读取延迟了启动后的书源读取。此处已恢复原有顺序，启动时序专项用例已通过。排除已在 `cb0502c` 基线上复现的 10 分钟启动闸门超时后，复跑为 1,088 项通过、2 项跳过、7 项失败；剩余的目录字体、缓存窗口、旧规则刷新和启动品牌标记失败均已在该基线复现。

## 2026-12-05 增量：订阅定义管理与 RSS 声明式规则

- **订阅定义管理**。「书源管理 → 订阅定义」可直接新增、编辑名称／地址／类型，按名称或地址筛选，多选后确认删除。手动保存检查重复地址，编辑保留原 ID、排序和更新记录。重置顺序不移动条目，只按当前顺序重新编号。操作只变更本机定义，不联网、不删除之前导入的内容；手动获取和 `sourceSub.json` 恢复保持原流程。 [上游管理流程](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/rss/subscription/RuleSubViewModel.kt#L66)
- **RSS 静态分类与规则**。导入保留静态 `sortUrl`、列表 `ruleArticles`、标题／日期／摘要／链接规则、`ruleNextPage` 和 `ruleContent`。选择分类不联网；点「读取」按声明式规则提取文章，列表前缀 `-` 倒序。选择器使用现有 CSS、旧式规则、XPath 或 JSONPath 子集。没有列表规则时仍解析标准 RSS／Atom。曾经只保存元数据的 RSS 源需要重新导入原 JSON 才能恢复规则。 [上游列表解析](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/model/rss/RssParserByRule.kt#L39)
- **分页和正文**。「下一页」使用规则提取的链接，或以 `PAGE` 配合 `{{page}}` 数字模板逐页读取；去重并检查循环，每个列表会话最多 10 页或 100 条去重文章；空末页结束翻页。用户点「读取正文」后才访问文章链接，显示提取出的纯文本。维持同源 HTTP(S) GET、响应上限和取消。不执行脚本，不进入 WebView，也不使用来源凭据或后台更新。Web 不请求和应用同源的订阅地址，以避免携带浏览器凭据；浏览器不提供可验证的重定向时，不自动跟随。 [上游正文入口](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/model/rss/Rss.kt#L99)

**本批验收**。格式检查和静态分析通过，书源相关回归 686 项通过、2 项跳过。排除已在基线复现的启动闸门超时后，全量复跑 1,125 项通过、2 项跳过、7 项基线失败。Web 构建通过。Android 重新构建 `0.1.5+5` 通用 APK，核对了 APK v2 签名、包名、版本、文件完整性和三种 CPU 架构。本机仍使用 Android Debug 证书，没有新增真机安装或真实源验收。本次在此范围收尾。

## 已识别的后续安全迁移能力（非上游完整功能清单）

以下能力仍不受当前实现支持。其中能在安全边界内定义清晰语义的部分会作为后续增量单独设计、测试和验证；Cookie/WebView、未审查远程规则、DRM 绕过、代理绕过与广泛存储权限继续排除。未列出的 Legado 功能也不能据此视为已迁移。

- 本地目录扫描与无界导入：当前已从单文件扩展为用户明确选择的 1–5 个 TXT/EPUB 原子批次；仍不提供文件夹选择、递归扫描、后台任务、归档选项或广泛存储权限。不能把有限批量导入等同于上游 [ImportBookScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/import/local/ImportBookScreen.kt) 的完整设备导入功能。
- 完整备份、远程书库与跨设备同步：当前可对既有安全本地子集做密码加密导出，但仍不导出网络书、书源规则、凭据或远程缓存，也不提供云同步、WebDAV、远程书库或加密密钥托管。不能把本地安全子集当成上游 [BackupConfigScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/config/backupConfig/BackupConfigScreen.kt)、[WebDAV 进度同步](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/data/repository/WebDavReadingProgressRepository.kt) 或 [RemoteBookScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/import/remote/RemoteBookScreen.kt) 的全量替代；端点密钥、远程保留、冲突与删除策略必须独立设计。
- 跨设备与完整阅读历史：当前已提供有界本地章节里程碑，以及临时的事件/书籍筛选；仍不保留逐页浏览轨迹、不提供日期范围、统计、热力图或日历，不将活动同步或写入备份，也不持久化筛选条件。这些取舍避免持续追踪、网络同步和迁移文件膨胀，不能视为上游 [ReadRecordOverviewScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/readRecord/ReadRecordOverviewScreen.kt) 的完整统计能力等价。
- 完整自动阅读与阅读偏好：当前仅提供当前会话的分页 5/10/20 秒自动翻页；没有滚动自动阅读、倒计时/阅读时长统计、跨设备速度同步、后台服务或悬浮窗。不能把它当作上游 [AutoReadSheet](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/sheet/AutoReadSheet.kt) 或完整主题/偏好系统的等价实现。
- 额外本地格式：PDF、MOBI/KF 系列和 UMD 等上游格式入口（[LocalBook](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/model/localBook/LocalBook.kt)、[PdfFile](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/model/localBook/PdfFile.kt)、[MobiFile](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/model/localBook/MobiFile.kt)）仍未迁移；解析隔离、畸形归档限制、DRM 策略、渲染语义与无障碍将作为独立安全增量设计。
- 书源登录、Cookie/WebView 和来源脚本宿主接口：仍排除登录态、跨域浏览器状态和携带网络或凭据上下文的脚本运行时。 [上游登录入口](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/login/SourceLoginSheets.kt) · [上游 Cookie 管理](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/help/http/CookieManager.kt)
- 完整书源规则方言：[兼容矩阵](SOURCE_COMPATIBILITY.md)列出当前可运行的规则与平台边界。上游应用级脚本缓存属于宿主接口。read-pilot 的规则变量按一次解析独立保存。
- 完整选区标注与标注管理：当前支持当前书的三色段落标注、本机管理、有效项回跳、失效筛选和确认删除，以及滚动模式的单段唯一文字选区标注；跨段选择、跨书总览、标注导入导出、备份、同步或来源端标注仍未迁移。不能将其视为上游 [MarkingSelectionMenu](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/read/MarkingSelectionMenu.kt) 的等价实现。
- 漫画、音频书、视频与完整朗读：当前只有 Android 当前章节的有界系统本机朗读；上游的 [MangaReaderScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/manga/MangaReaderScreen.kt)、[AudioPlayScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/book/audio/AudioPlayScreen.kt) 的媒体格式、播放队列、下载与无障碍能力仍未迁移。云端 TTS、悬浮窗权限、声音凭据和文本上传继续排除。
- 动态配色与复杂自定义主题：当前已有纸张、明亮、夜间、青苔、晨雾五种固定本机配色，以及三种本地排版预设；上游的 [ThemeConfigScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/config/themeConfig/ThemeConfigScreen.kt) / [ThemeManageScreen](https://github.com/HapeLee/legado-with-MD3/blob/b21025d3769ec9c4028514914f3c555a1ba284b8/app/src/main/java/io/legado/app/ui/config/themeManage/ThemeManageScreen.kt) 中的动态 Monet、任意自定义色值、外部主题包和复杂主题管理仍未迁移，不承诺逐像素或系统动态配色等价。

“迁移 Legado 全部功能”不等于无限制兼容。登录、Cookie/WebView、媒体、解密/DRM、来源提供的任意原生/脚本/文件/设备桥、代理或浏览器安全绕过不属于当前安全边界；本批 Android 系统朗读是经审计的应用自有窄通道例外，不接受来源输入或任意方法调用。现有应用也不承诺逐像素复刻其他产品界面。以上未迁移能力不会被本批测试、截图或图标验收伪称已支持。
