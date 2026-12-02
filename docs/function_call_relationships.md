# 智读 (Zhidu) 类/函数调用关系图

> **文档版本**: v2.18 | **更新日期**: 2026-11-20 | **基于代码版本**: v1.9

---

## 一、全局架构调用关系

```
┌─────────────────────────────────────────────────────────────────────────┐
│                           main.dart (入口)                               │
│  initDesktopWindow()  →  window_manager + screen_retriever（从 settings.json 恢复上次窗口状态） │
│  Service 初始化链:                                                        │
│    LogService → SettingsService → FileStorageService → StorageConfig     │
│    → BookService → AIService → AiPrompts → SummaryService                │
│    → LibraryImportService                                                │
│  FormatRegistry.register('.epub', EpubParser())                          │
│  FormatRegistry.register('.pdf', PdfParser())                            │
└─────────────────────────────────────────────────────────────────────────┘
        │
        └── runApp(ZhiduApp)
                │
                ├── home: HomeScreen
                │       └── BookCard ──→ BookScreen
                │
                ├── settings: SettingsScreen
                │       ├── AiConfigScreen
                │       └── 主题/语言/书库设置（内联）
                │
                └── 全局监听 (ValueNotifier):
                        ├── SettingsService.themeMode → AppTheme
                        └── SettingsService.languageSettings → AppLocalizations
```

---

## 二、模块间依赖矩阵

| 调用方 \ 被调用方 | BkSvc | AiSvc | SumSvc | FormatReg | EpubPsr | PdfPsr | SetSvc | OpfRdr | LogSvc | FileSvc | LibImpSvc |
|-------------------|:-----:|:-----:|:------:|:---------:|:-------:|:------:|:------:|:------:|:------:|:-------:|:--------:|
| **main.dart**     |   ✓   |   ✓   |   ✓    |     ✓     |   ✓     |   ✓    |   ✓    |   —    |   ✓    |   ✓    |    ✓     |
| **HomeScreen**    |   ✓   |   —   |   —    |     ✓     |   —     |   —    |   —    |   —    |   —    |   —    |    ✓     |
| **BookScreen**    |   ✓   |   ✓   |   ✓    |     ✓     |   —     |   —    |   —    |   —    |   ✓    |   —    |    —     |
| **ChapterScreen** |   ✓   |   ✓   |   ✓    |     ✓     |   —     |   —    |   —    |   —    |   ✓    |   —    |    —     |
| **AiConfigScreen**|  —   |   ✓   |   —    |     —     |   —     |   —    |   ✓    |   —    |   ✓    |   —    |    —     |
| **SettingsScreen**|  ✓   |   —   |   —    |     —     |   —     |   —    |   ✓    |   —    |   —    |   —    |    ✓     |
| **BookService**   |  —   |   —   |   —    |     ✓     |   —     |   —    |   —    |   ✓    |   ✓    |   ✓    |    —     |
| **AIService**     |  ✓   |   —   |   —    |     —     |   —     |   —    |   ✓    |   —    |   ✓    |   —    |    —     |
| **SummaryService**|  ✓   |   ✓   |   —    |     ✓     |   —     |   —    |   —    |   —    |   ✓    |   ✓    |    —     |
| **SettingsSvc**   |  ✓   |   ✓   |   —    |     —     |   —     |   —    |   —    |   —    |   ✓    |   ✓    |    —     |
| **LibraryImportService** | ✓ | — | — | — | — | — | — | — | ✓ | — | — |
| **EpubParser**    |  —   |   —   |   —    |     —     |   —     |   —    |   —    |   —    |   ✓    |   —    |    —     |
| **PdfParser**     |  —   |   —   |   —    |     —     |   —     |   —    |   —    |   —    |   ✓    |   —    |    —     |

> 缩写对照: BkSvc=BookService, AiSvc=AIService, SumSvc=SummaryService, FormatReg=FormatRegistry, EpubPsr=EpubParser, PdfPsr=PdfParser, SetSvc=SettingsService, OpfRdr=OpfReaderService, LogSvc=LogService, FileSvc=FileStorageService, LibImpSvc=LibraryImportService

---

## 三、核心业务流程调用链

### 3.1 书籍导入流程

```
HomeScreen._importBook()
    │
    ├── BookService().importBook()
    │       └── importBookFromPath(filePath)
    │               │
    │               ├── OpfReaderService.readFromSameDirectory(filePath)
    │               │       └── _parseOpfContent() → OpfMetadata
    │               │
    │               ├── 识别格式 (扩展名) → FormatRegistry.getParser(extension)
    │               │       ├── .epub → EpubParser().extractBasicMetadata(filePath, bookId)
    │               │       │           └── 只读 dc:title/dc:creator/dc:language + 封面（不解析章节）
    │               │       │
    │               │       └── .pdf → PdfParser().extractBasicMetadata(filePath, bookId)
    │               │                   └── 只读文件名标题 + 首页封面（跳过章节检测）
    │               │
    │               ├── 合并 OPF 元数据 + 基本信息 → Book 对象
    │               │       ├── opfMetadata.title ?? basicInfo.title ?? 文件名
    │               │       ├── opfMetadata.author ?? basicInfo.author ?? '未知作者'
    │               │       ├── opfMetadata.language
    │               │       └── ...
    │               │
    │               ├── FileStorageService().writeJson(metadataPath, book.toJson())
    │               ├── FileStorageService().writeJson(booksIndexPath, booksList)
    │               └── 返回 Book 对象（摘要生成不在此处触发）
    │
    └── UI 刷新: setState() → 书架更新、新书显示
```

### 3.1.1 Calibre 书库导入流程

```
SettingsScreen._browseCalibreLibrary() / _refreshCalibreLibrary()
    │
    └── LibraryImportService().startImport(libraryPath)
            │
            ├── BookService.scanCalibreOpfFiles(libraryPath)
            │       └── 递归扫描 metadata.opf，跳过隐藏目录(.caltrash/.calnotes)
            │
            └── _runImportLoop() 后台循环
                    ├── BookService.importOpfFile(opfPath)
                    │       ├── OpfReaderService.parseOpf() → OpfMetadata
                    │       ├── 封面从 guide 段落读 reference type="cover"
                    │       ├── _findBookFile() 定位 .epub/.pdf
                    │       ├── title+author 去重
                    │       └── _saveBooksIndex + _saveBookMetadata
                    │
                    ├── 每 10 本: refreshSignal++ → HomeScreen setState
                    └── 完成: refreshSignal++ → _deleteProgress()
```

### 3.2 阅读 + 缩写查看 + 译文查看流程

```
HomeScreen.BookCard.onTap → Navigator.push(BookScreen) 书籍详情
    │
    ├── BookScreen.initState()
    │       ├── _updateLastReadAt()  (更新最后阅读时间并持久化)
    │       └── _loadChapters() → 命中内存缓存直接显示；否则 ensureBookFileLocal()（非本地复制到应用目录）→ EpubParser.getChapters()（后台 isolate 解析）→ 保存 totalChapters → 出版信息补充（异步，不阻塞首屏）
    │
    ├── BookScreen.build() (单页：封面行 + 章节列表，无Tab)
    │       ├── 封面行「阅读」按钮 → _startReading()
    │       │       ├── 先 getBookById() 刷新 _book（避免使用过期快照）
    │       │       ├── [lastChapterIndex > 0] _resumeReading(index) → _openChapter(章节, 恢复页码)
    │       │       ├── [lastChapterIndex == -1] 上次停在开头页 → _loadOpeningContent() → _openOpening(opening, 恢复页码)
    │       │       ├── [lastChapterIndex == 0] 上次停在第一章 → _openChapter(首章, initialPagedPage)
    │       │       ├── [PDF] _openChapter(首章, initialPage: 1 / lastPageIndex+1)
    │       │       │       （PDF 无前置页，initialPage 为 1 基全书页码；子章节按自身 startPage 定位）
    │       │       └── [lastChapterIndex == null] 首次阅读 → _loadOpeningContent()（EPUB 前置页）
    │       │               └── 返回 RenderedContent（spine 首文件，经 EpubCssEngine 内联 CSS/图片 + SVG 封面转 <img> + 提取内嵌字体）
    │       │                       ├── html 非空 → _openOpening(rendered) → ChapterScreen(openingContent + openingFonts + openingIsVertical + openingPlainText)
    │       │                       └── 空 → _openChapter(首章)
    │       └── 点击章节 → _openChapter(chapter) → Navigator.push(ChapterScreen)
    │
    └── ChapterScreen (垂直Tab: 原文(0) | 缩写(1) | 译文(2) | 目录(3)，默认进入原文)
            │   （AI 未配置：隐藏缩写与译文 → 原文(0) | 目录(1)；
            │     已配置且书籍语言==程序语言：隐藏译文 → 原文(0) | 缩写(1) | 目录(2)；
            │     扫描版 PDF：仅当该 AI 配置保存的视觉结论为支持看图时显示缩写/译文，否则隐藏）
            │
            ├── initState()
            │       ├── AI 未配置 → _showSummaryTab=false、_showTranslationTab=false（一概隐藏）
            │       ├── 扫描版且配置不支持看图 → 缩写/译文同样隐藏；支持看图 → 显示（可 OCR）
            │       ├── _shouldShowTranslationTab()（OPF dc:language 标准化后与程序语言比较）
            │       ├── 初始化 TabController(2 + 缩写 + 译文) → 默认 index 0 = 原文
            │       ├── 内容就绪后 _hideTranslationTabIfSameLanguageByContent()（书籍无语言时按正文检测一次，
            │       │       与程序语言一致 → _setTranslationTabVisible(false) 重建 TabController）
            │       ├── _initializeLanguageSettings()（源语言检测 + 目标语言）
            │       ├── [PDF] _initializePdf()（创建 PdfReadingController，不建 BookPaginator）
            │       │       ├── 章节缺失 → _loadPdfChapters()（_fetchAllChapters 后台解析 → 同步章节）
            │       │       └── 否则 _syncPdfChapter(_resolveInitialPdfPage())
            │       └── [EPUB] _initializeContent()（openingContent / chapterContent / filePath）
            │               ├── _loadEmbeddedFonts()（EPUB 内嵌字体经 FontLoader 注册）
            │               └── _checkContentLength()（内容过短置灰缩写 Tab）
            │
            ├── 原文 Tab 渲染（_buildOriginalTextView）
            │       ├── [PDF] PdfReadingView（PdfReadingController 持全书页码；文档只打开一次，
            │       │       窗口变化只重算渲染缩放；底部显示 当前页 / 总页数）
            │       │       ├── 页面适配菜单（AppBar format_size）：整页（contain 居中）/ 全宽（按窗宽缩放）
            │       │       │       └── 全宽：页高于窗口时页内纵向滚动（滚轮 / ↑↓ / PgUp PgDn 由 _scrollVertically 驱动），
            │       │       │               到达页边界后需继续滚动并停留 350ms 才翻页（pdfBoundaryTurnDecision）
            │       │       ├── 点击按页面实际显示范围左/右 1/3 翻页（整页/全宽两种几何），页面外留白按所在侧处理
            │       │       ├── 深色模式压暗：pdfDarkModeDimFilter(Brightness) 对整页套 85% 亮度滤镜（浅色不处理）
            │       │       └── 翻页入口：点击 / ←→ / 整页下滚轮与 ↑↓、PgUp PgDn / 滑动越界
            │       ├── [竖排] VerticalText（tategaki，writing-mode: vertical-rl/lr）
            │       ├── [分页] PagedReadingView（纯视图：渲染页 + 离屏测量，默认模式）
            │       │       ├── PagedReaderController（章节内容/块/页列表/当前页/目标/过渡）
            │       │       │       └── open(html)/openPages(pages)：自行测量 或 直接采用后台分页结果
            │       │       └── 底部页码指示：就绪时显示全书页码（本章起始页 + 页内偏移 / 全书总页数），
            │       │               否则回退章节内页码（单独 widget，只监听页码信息，避免重绘整页）
            │       └── [滚动] HtmlWidget（flutter_widget_from_html_core）
            │
            ├── 全书后台分页（BookPaginator + BookPaginatorHost）
            │       ├── _onReaderLayout(w,h)（控制器上报可用宽高）→ configure(w,h, exclude: 当前章)
            │       │       └── 尺寸变化 → 全部失效，按「当前章 → 下一章/上一章 → 前缀章 → 其余」重排
            │       ├── 逐章 loader(index) → RenderedContent → buildHtmlBlocks → 离屏列测高 → paginateBlocks
            │       ├── 当前章由控制器测量，测完 adopt() 回填（避免重复测量、页码一致）
            │       ├── 已分页章节：_navigateToChapter 直接用 pagesFor(index) → _reader.openPages()
            │       │       （跨章无需现场测量，无白屏等待）
            │       └── 可视章节页列表变化（尺寸重排）→ _reader.replacePages()（按页起始块保持阅读位置）
            │
            ├── 缩写 Tab → _loadAbbreviation()（普通书籍仅读缓存，不生成）
            │       ├── SummaryService.getChapterAbbreviation()
            │       └── [扫描版且可 OCR] 切换 Tab 时 _ensureTextContentThenAbbreviate()：
            │               先 OCR（进度提示）→ AIService 生成缩写 → saveChapterAbbreviation() 写缓存
            │
            ├── 译文 Tab → _ensureTranslation()（切换到译文 Tab 时触发；Tab 隐藏时不执行）
            │       ├── [扫描版且可 OCR] _ensureTextContent() 走 PdfOcrService 逐页识别（进度提示）
            │       └── SummaryService.ensureChapterTranslation()（读缓存或流式生成）
            │
            ├── 目录 Tab → ChapterDirectory（复用书籍详情页封面 + 章节列表）
            │       ├── [EPUB] _jumpFromDirectory() → 跨章 _navigateToChapter(index, anchor) / 同章 _reader.retarget()
            │       └── [PDF] _jumpToPdfChapter() → _pdfReader.jumpToPage(章节 startPage)
            │
            ├── [PDF] 页码变化 _onPdfPageChanged(page)（PdfReadingView.onPageChanged）
            │       ├── _syncPdfChapter(page)：_chapterIndexForPage → 切章节标题/索引，清理上一章缩写/译文缓存
            │       ├── 译文 Tab 先 _ensureTextContent()：按当前页所属章节提取文本（原文不提取）
            │       │       └── [扫描版且可 OCR] PdfOcrService.ensureBookOcr()：优先当前章节页，
            │       │               再整本其余页；逐页渲染→视觉模型识别→缓存 ocr/page-XXXX.txt，
            │       │               已缓存页跳过，进度按整本页数回调，离开页面取消
            │       └── _scheduleSaveReadingPosition()：保存 pdfReadingPositionFor()，进度 pdfReadingProgress()
            │
            └── 翻章（上一章/下一章）→ _navigateToChapter()（原地渲染，不触发路由）
                    ├── 更新 _currentIndex/_title，保留旧内容后台加载
                    ├── _loadChapterContent(target) → getChapterContentMerged() → RenderedContent（复用 _chapters，无需重复解析）
                    ├── _loadAbbreviation()（读取新章节缓存摘要）
                    ├── 内容就绪后 _reader.open(html, target)：「打开到某位置」的意图交给控制器
                    └── 翻页入口统一：点击左右 1/3 / 键盘 ←→ / 鼠标滚轮 / 滑动越界
                        全部经 PagedReaderController.turnPage(±1)
                        ├── 章内：页列表还有相邻页 → PageView 翻页
                        ├── 章节边界：onBoundary(delta) → ChapterScreen._onReaderBoundary()
                        │       ├── 普通章节：_navigateToChapter()（向后落新章首页、向前落上一章末页）
                        │       ├── 第一章首页向前翻：_openOpeningPage(lastPage: true) 回到开头页末页
                        │       │       （开头页 = 封面/目录/版权等未列入章节的前置页，_showingOpening）
                        │       └── 开头页末页向后翻：_navigateToChapter(0) 进入第一章首页；开头页首页向前翻无操作
                        ├── _positioning：换章定位完成前忽略翻页输入
                        ├── _exitingBlocks：过渡中的旧页（滑出）；分页稳定后 260ms 统一过渡
                        │       （当前页层始终包在同一层级的 SlideTransition，避免过渡结束时
                        │        PageView 被重建回到第 0 页；旧页层不铺不透明底色，避免白页闪块）
                        ├── 点击左右 1/3：原始指针 down/up 判定（位移 ≤ kTouchSlop 才算点击）
                        │       HTML 的 <a> 自带 GestureDetector 会抢走点击，故不用 GestureDetector.onTapUp
                        ├── 滑动越界：PageView 用 ClampingScrollPhysics（越界时页面不位移，切章不会跳回）；
                        │       OverscrollNotification 累计超过 12px 才翻章（负=越过开头→上一章、正=越过末尾→下一章），
                        │       兼容 Bouncing 平台的 ScrollUpdate 越界 pixels 判定
                        └── _switchingChapter：上一章内容加载完成前忽略新的翻章请求
```

### 3.3 翻译流程

```
ChapterScreen._ensureTranslation()
    │
    └── SummaryService.ensureChapterTranslation(bookId, chapterIndex, content, ...)
            │
            ├── getTranslation() 读缓存 → 命中直接返回
            │
            ├── 未命中 → generateTranslationStream()
            │       ├── 防止重复生成 (_generatingTranslationKeys)
            │       └── AIService.translateContent(...)
            │               └── _callAIStream() → SSE 流式响应
            │                   └── onContentUpdate 回调 → _notifyTranslationContent()
            │
            ├── saveTranslation() → FileStorageService().writeText()
            │
            └── 再读缓存返回
```

### 3.4 设置变更流程

```
SettingsScreen / AiConfigScreen
    │
    └── SettingsService().updateXxxSettings(newValue)
            │
            ├── 更新内部状态
            ├── _saveSettings()
            │       └── FileStorageService().writeJson(settingsPath, appSettings.toJson())
            │
            └── ValueNotifier 通知所有监听器
                    ├── themeMode → ZhiduApp._onAppSettingsChanged()
                    │       └── 重建 MaterialApp (全新主题)
                    ├── languageSettings → ZhiduApp._onAppSettingsChanged()
                    │       └── setState → 更新界面语言 Locale
                    └── aiSettings → AIService._onAiSettingsChanged()
```

---

## 四、Service 层详细调用关系

### 4.1 AIService → 被调用方

| AIService 方法 | 调用方 |
|---|---|
| `AIService()` (构造) | main.dart |
| `_loadConfig()` (内部) | 构造时、SettingsService 变更时 |
| `translateContent()` | SummaryService.generateTranslationStream() |
| `testConnection()` | AiConfigScreen 测试按钮 |
| `detectLanguageFromContent()` | `detectSourceLanguage()` |
| `detectSourceLanguage()` | ChapterScreen._initializeLanguageSettings() |
| `detectSystemLanguage()` | `resolveOutputLanguage()` |
| `resolveOutputLanguage()` | AIService 译文生成方法, ChapterScreen._initializeLanguageSettings() |
| `needsTranslation()` | (已废弃，ChapterScreen 改用源语言==目标语言判断) |
| `convertLanguageCodeToStandard()` | `detectSourceLanguage()` |
| `_callAIStream()` (内部) | 所有流式方法 |
| `_callMessagesStream()` (内部) | `_callAIStream()`、`ocrImageStream()`（支持图文消息） |
| `ocrImageStream()` / `ocrImage()` | PdfOcrService._ocrPage() |
| `probeVisionSupport()` | AiConfigScreen._saveConfig()、ensureVisionCapabilityProbed() |
| `ensureVisionCapabilityProbed()` | main.dart（旧配置缺少视觉结论时启动后补测一次） |
| `get visionByModelName` (AiSettings) | 视觉探测失败时的兜底 |
| `get config` | SummaryService, SettingsScreen |
| `get availableModels` | AiConfigScreen |
| `get isConfigured` | ChapterScreen |
| `get supportsVision` | PdfOcrService（只读配置中保存的视觉探测结论） |

### 4.2 SummaryService → 被调用方

| SummaryService 方法 | 调用方 |
|---|---|
| `SummaryService()` (构造) | ChapterScreen |
| `getChapterAbbreviation()` | ChapterScreen._loadAbbreviation() |
| `saveChapterAbbreviation()` | (无调用方，保留供后续使用) |
| `getTranslation()` | SummaryService.ensureChapterTranslation() |
| `saveTranslation()` | SummaryService.generateTranslationStream() |
| `generateTranslationStream()` | SummaryService.ensureChapterTranslation() |
| `ensureChapterTranslation()` | ChapterScreen._ensureTranslation() |
| `registerTranslationCallback()` | ChapterScreen._ensureTranslation() |
| `unregisterTranslationCallback()` | ChapterScreen.dispose(), ChapterScreen._navigateToChapter() |
| `stripHtml()` | ChapterScreen._checkContentLength() |
| `shouldAbbreviate()` | ChapterScreen._checkContentLength() |
| `removeThinkingProcess()` | 内部（缩写/译文读取时清理 AI 思考标签） |

### 4.2b PdfOcrService → 被调用方

| PdfOcrService 方法 | 调用方 |
|---|---|
| `PdfOcrService.isAvailable` | ChapterScreen._canOcr（读 AIService.supportsVision） |
| `ensureBookOcr()` | ChapterScreen._ocrChapterText()（进度回调 / 取消回调） |
| `chapterText()` | ChapterScreen._ocrChapterText()（拼接当前章节页码范围缓存） |
| `readCachedPageText()` (内部) | chapterText()、ensureBookOcr() 跳过已缓存页 |
| `_ocrPage()` (内部) | 先用 `page.loadText()` 文本层，否则 `_renderPagePng()` → AIService.ocrImage() |
| `_renderPagePng()` (内部) | pdfrx `page.render(width:1600)` → `image` 编码 PNG |

### 4.3 SettingsService → 被调用方

| SettingsService 方法 | 调用方 |
|---|---|
| `SettingsService()` (构造) | main.dart |
| `init()` | main.dart |
| `get settings` | AIService._loadConfig(), 各设置页面 |
| `get aiSettings` (ValueNotifier) | AIService, AiConfigScreen |
| `updateAiSettings()` | AiConfigScreen |
| `setThemeMode()` | SettingsScreen |
| `updateLanguageSettings()` | SettingsScreen |
| `get themeMode` (ValueNotifier) | ZhiduApp, AppTheme |
| `get languageSettings` (ValueNotifier) | ZhiduApp, SettingsScreen |
| `get calibreLibraryPath` (ValueNotifier) | SettingsScreen |
| `setCalibreLibraryPath()` | SettingsScreen._browseCalibreLibrary() |
| `get bookshelfSortType` (ValueNotifier) | HomeScreen |
| `setBookshelfSortType()` | HomeScreen |

### 4.4 LibraryImportService → 被调用方

| LibraryImportService 方法 | 调用方 |
|---|---|
| `LibraryImportService()` (构造) | main.dart, HomeScreen, SettingsScreen |
| `init()` | main.dart |
| `startImport()` | SettingsScreen._browseCalibreLibrary(), _refreshCalibreLibrary() |
| `saveProgress()` | ZhiduApp.onWindowClose() |
| `get refreshSignal` (ValueNotifier) | HomeScreen |
| `_runImportLoop()` (内部) | init(), startImport() |
| `_saveProgress()` (内部) | startImport(), _runImportLoop(), saveProgress() |
| `_deleteProgress()` (内部) | init(), _runImportLoop() |

---

## 五、Screen 层导航/调用关系

```
ZhiduApp (MaterialApp)
    │
    ├── HomeScreen
    │       ├── AppBar搜索框 → 过滤书籍
    │       ├── FAB → BookService().importBook() → 文件选择 → 导入
    │       └── BookCard.onTap → Navigator.push(BookScreen)
    │
    ├── BookScreen (接收 Book 对象)
    │       ├── 章节列表 → Navigator.push(ChapterScreen)
    │       ├── 阅读按钮 → _startReading() → 第一页（EPUB: getOpeningContent / PDF: initialPage 全书页码）
    │       ├── 首次解析 → _detectScannedIfNeeded() → PdfParser.detectIsScanned() → Book.isScanned（持久化）
    │       └── 返回 → Navigator.pop()
    │
    └── ChapterScreen (接收 bookId + chapterIndex)
                    ├── 垂直Tab: 原文 | 缩写 | 译文 | 目录
                    │       （AI 未配置→仅原文+目录；扫描版且配置不支持看图→同样仅原文+目录）
                    ├── [PDF] 原文 → PdfReadingView 逐页渲染（全书页码、目录跳页）
                    ├── 缩写Tab → 读缓存（getChapterAbbreviation）；扫描版可 OCR 时生成并缓存
                    ├── 译文Tab → SummaryService.ensureChapterTranslation()
                    │       └── 扫描版可 OCR 时先 PdfOcrService.ensureBookOcr()（进度提示）
                    ├── 上一章/下一章 → _navigateToChapter()（原地渲染）
                    └── 返回 → Navigator.pop()
```

---

## 六、模型依赖关系

```
BookService         → Book, Chapter
EpubParser          → BookMetadata, Chapter, RenderedContent
EpubCssEngine       → RenderedContent, EmbeddedFont
PdfParser           → BookMetadata, Chapter, RenderedContent
AIService           → AiPrompts, AiSettings (直接使用 AppSettings 中的 AiSettings)
SummaryService      → Chapter (通过abbr-XXX-lang.md存储缩写、chapter-XXX-lang.html存储译文)
PdfOcrService       → AIService.ocrImage()、StorageConfig（ocr/page-XXXX.txt）
SettingsService     → AppSettings, AiSettings, ThemeSettings, LanguageSettings, BookSortType, WindowState
OpfReaderService    → OpfMetadata
LibraryImportService → LibraryImportTask

Chapter 模型包含:
  ├── bookId: String (可选)
  ├── index: int
  ├── title: String
  ├── location: ChapterLocation
  ├── level: int
  ├── htmlContent: String?
  └── objectiveSummary: String?

Book 模型包含:
  ├── String id, title, author, filePath, coverPath
  ├── BookFormat format (epub/pdf)
  ├── int totalChapters
  ├── DateTime addedAt, lastReadAt
  ├── double readingProgress
  ├── int? lastChapterIndex, lastPageIndex（续读位置）
  ├── bool? isScanned（null=未检测；扫描版 PDF 无文本层，阅读页据此隐藏缩写/译文 Tab）
  └── String? language, publisher, publishDate（OPF 元数据字段）

章节缩写独立存储在 books/{bookId}/abbr-{index}-{lang}.md，译文存储在 chapter-{index}-{lang}.html
```

---

## 七、数据持久化调用关系

```
写操作:
SettingsService._saveSettings()
    → FileStorageService().writeJson(settings.json, appSettings.toJson())

SettingsService.saveWindowState()（仅退出时调用一次，随 settings.json 写入）
    → FileStorageService().writeJson(settings.json, appSettings.toJson())

BookService._saveBooksIndex()
    → FileStorageService().writeJson(books.json, booksList)

BookService._saveBookMetadata()
    → FileStorageService().writeJson(metadata.json, book.toJson())

SummaryService.saveChapterAbbreviation()
    → FileStorageService().writeText(abbr-XXX-lang.md, markdownContent)

SummaryService.saveTranslation()
    → FileStorageService().writeText(chapter-XXX-lang.html, htmlContent)

PdfOcrService.ensureBookOcr()
    → FileStorageService().writeText(ocr/page-XXXX.txt, pageText)

读操作:
SettingsService.init()
    → FileStorageService().readJson(settings.json)

BookService._loadBooks()
    → FileStorageService().readJson(books.json)

BookService.getBook()
    → FileStorageService().readJson(metadata.json)

SummaryService.getChapterAbbreviation()
    → FileStorageService().readText(abbr-XXX-lang.md)

PdfOcrService.chapterText()
    → FileStorageService().readText(ocr/page-XXXX.txt)
```

---

## 八、设计模式总结

| 模式 | 应用位置 | 说明 |
|------|----------|------|
| **单例模式** | 所有 Service 类 | 全局唯一实例，通过工厂构造函数 `factory` 实现 |
| **工厂模式** | `FormatRegistry.register()` | 扩展名 → 解析器映射，动态创建解析器 |
| **策略模式** | `BookFormatParser` 接口 | `EpubParser` / `PdfParser` 实现统一接口 |
| **观察者模式** | `ValueNotifier` + 流式回调 | 设置变更通知 / 流式内容实时推送 |
| **防重复** | `_generatingTranslationKeys` | 防止重复生成同一章节译文 |
| **回调注册** | `registerTranslationCallback` | UI 注册回调监听流式译文 |

---

## 九、完整类图 (UML 风格)

```
┌──────────────────────────────────────────────────────────────────┐
│                        MODELS (数据模型)                           │
├──────────────────────────────────────────────────────────────────┤
│  Book                      Chapter               ChapterLocation  │
│  - id: String              - bookId: String       - href: String? │
│  - title: String           - index: int           - startPage: int?│
│  - author: String          - title: String        - endPage: int? │
│  - coverPath: String?      - location: ChapterLocation            │
│  - filePath: String        - level: int                           │
│  - format: BookFormat      - htmlContent: String?                 │
│  - totalChapters: int      - objectiveSummary: String?            │
│  - lastChapterIndex: int   （-1 = 开头页）                         │
│  - lastPageIndex: int                                             │
│  - readingProgress: double                                        │
│  - addedAt: DateTime                                              │
│  - lastReadAt: DateTime?                                          │
│  - language: String?                                              │
│                                                                    │
│  OpfMetadata (定义在 book.dart)   AppSettings     AiSettings       │
│  - title: String?                 - ai: AiSettings - provider      │
│  - author: String?                - theme         - apiKey         │
│  - language: String?              - language      - model          │
│  - coverPath: String?             - calibreLibraryPath: String?    │
│                                                  - baseUrl        │
│                                                                    │
│  BookMetadata (定义在 book_format_parser.dart)                    │
│  - title / author / totalChapters / coverPath? / language?        │
│                                                                    │
│  ReaderTypography (定义在 reader_typography.dart)                  │
│  - fontSize / lineHeight / paragraphSpacing（null = 书未定义）      │
│                                                                    │
│  RenderedContent (定义在 rendered_content.dart)                    │
│  - html: String                                                    │
│  - fonts: List<EmbeddedFont>                                       │
│  - isVertical: bool                                                │
│  - plainText: String                                               │
│                                                                    │
│  EmbeddedFont (定义在 rendered_content.dart)                       │
│  - family: String                                                  │
│  - bytes: List<int>                                                │
└──────────────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────────────┐
│                       SERVICES (业务服务)                          │
├──────────────────────────────────────────────────────────────────┤
│                                                                  │
│  BookService              AIService              SummaryService   │
│  ─────────────            ──────────             ───────────────  │
│  + books (getter)         + translateContent()   + getChapterAbbreviation()│
│  + importBook()           + testConnection()     + saveChapterAbbreviation()│
│  + importBookFromPath()   + detectLanguageFromContent()           │
│  + scanCalibreOpfFiles()  + detectSourceLanguage()                │
│  + importOpfFile()        + resolveOutputLanguage()               │
│  + clearAllBooks()        + needsTranslation()   + getTranslation()│
│  + getBookById()          + fetchAvailableModels()+ saveTranslation()│
│  + deleteBook()           + _callAIStream()      + generateTranslationStream()│
│  + updateBook()                                  + ensureChapterTranslation()│
│  + ensureBookFileLocal()                         + registerTranslationCallback()│
│  + searchBooks()                                 + unregisterTranslationCallback()│
│  + _saveBooksIndex()                             + stripHtml()    │
│  + _saveBookMetadata()                           + shouldAbbreviate()│
│                                                  + removeThinkingProcess()│
│  SettingsService                                                  │
│  ───────────────                                                  │
│  + init()                                                         │
│  + settings (getter)                                              │
│  + themeMode (getter)                                             │
│  + aiSettings (getter)                                            │
│  + languageSettings                                               │
│  + updateAiSettings()     LogService                              │
│  + setThemeMode()         ──────────                              │
│  + updateLanguageSettings() + v() / d() / info() / w() / e()      │
│  + getSavedAiConfigForProvider()                                  │
│                                                                  │
│  FileStorageService        OpfReaderService       StorageConfig   │
│  ──────────────────        ────────────────       ─────────────   │
│  + writeJson()/readJson()  + readFromOpfFile()    + getAppDirectory()│
│  + writeText()/readText()  + readFromSameDirectory()+ getBooksIndexPath()│
│  + deleteFile()            - _parseOpfContent()   + getBookDirectoryPath()│
│  + deleteDirectory()                              + getBookDirectory()│
│                                                   + getBookMetadataPath()│
│                                                   + getBookSummaryPath()│
│                                                   + getChapterSummaryPath()│
│                                                   + getChapterTranslationPath()│
│                                                   + getCoverSavePath()│
│                                                   + saveCover()      │
│                                                                  │
│  LibraryImportService                                             │
│  ────────────────────                                             │
│  + init()                                                        │
│  + startImport(libraryPath)                                      │
│  + saveProgress()                                                │
│  + refreshSignal (ValueNotifier<int>)                            │
│  - _runImportLoop()                                              │
│  - _saveProgress() / _deleteProgress()                           │
└──────────────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────────────┐
│                    PARSERS (格式解析器)                             │
├──────────────────────────────────────────────────────────────────┤
│                                                                  │
│  <<interface>>               EpubParser              PdfParser        │
│  BookFormatParser            ──────────              ─────────        │
│  ────────────────            + parseMetadata()       + parseMetadata()│
│  + parseMetadata()           + extractBasicMetadata()+ extractBasicMetadata()│
│  + extractBasicMetadata()    + getChapters()         + getChapters() │
│  + getChapters()             + getChapterContent()   + getChapterContent()│
│  + getChapterContent()       + getChapterContentMerged()             │
│  + getChapterContentMerged() + getOpeningContent()   + getOpeningContent()│
│  + getOpeningContent()       + getAnchorText()       + getAnchorText()│
│  + getAnchorText()           + getReaderTypography() + getReaderTypography()│
│  + getReaderTypography()     + detectIsScanned()     + detectIsScanned()│
│  + detectIsScanned()         （EPUB 返回 null）       （PDF 按文本层判定）│
│                                                                  │
│  共享工具：bookTitleFromFilePath()（文件名 → 书名，EPUB/PDF 统一）    │
│  EpubParser 私有复用：_findArchiveFile / _findOpfFile / NCX 解析      │
│  StorageConfig.saveCover()：解析器封面写盘统一入口                    │
│                                                                  │
│  返回 RenderedContent? 的接口:                                     │
│   getChapterContentMerged / getOpeningContent                    │
│                                                                  │
│  EpubCssEngine (CSS 内联引擎)                                      │
│  ────────────────                                                 │
│  + render(chapterHtml, {frontMatter}) → RenderedContent          │
│  （csslib 解析 + cascadia 选择器匹配 + 字体提取 + 图片内联          │
│   + 链接颜色归一化：移除 <a> 写死 color，交由主题决定可读性）        │
│                                                                  │
│  FormatRegistry                                                   │
│  ──────────────                                                   │
│  + static register(extension, parser)                            │
│  + static getParser(extension) → BookFormatParser?               │
│  + static isSupported(extension)                                 │
│  + static getSupportedFormats()                                  │
│  + static clear()                                                │
└──────────────────────────────────────────────────────────────────┘

┌──────────────────────────────────────────────────────────────────┐
│                       SCREENS (UI页面)                             │
├──────────────────────────────────────────────────────────────────┤
│                                                                  │
│  HomeScreen               BookScreen            ChapterScreen    │
│  ──────────               ──────────            ─────────────    │
│  - BookService            - BookService         - SummaryService │
│                           - FormatRegistry      - AIService      │
│  + _importBook()          + _updateLastReadAt() + _initializeContent()│
│  + _sortedBooks()         + _loadChapters()     + _loadChapterContent()│
│  + _buildEmptyState()     + _startReading()     + _loadEmbeddedFonts()│
│  + _buildBookGrid()       + _openOpening()      + _loadAbbreviation()│
│                           + _openChapter()      + _ensureTranslation()│
│                                                 + _buildOriginalTextView()│
│                                                 + _navigateToChapter()│
│                                                 + _ocrChapterText()│
│                                                 + _ensureTextContentThenAbbreviate()│
│                                                 + _buildOcrProgressView()│
│                                                                    │
│  可复用组件 (lib/widgets/)                                          │
│  ────────────────                                                 │
│  PagedReadingView + PagedReaderController（分页阅读：控制器持页列表，视图渲染+测量） │
│  PdfReadingView + PdfReadingController（PDF 逐页阅读：整页/全宽适配、页内滚动、统一翻页手势、全书页码） │
│  BookPaginator + BookPaginatorHost（全书后台分页：逐章测量缓存、优先当前章、尺寸变化重排） │
│  html_pagination（buildHtmlBlocks / paginateBlocks / HtmlMeasureColumn 共用分页与测量） │
│  SvgAwareWidgetFactory（SVG data URI 渲染 + 错误兜底 + 列表标记右移 6px）            │
│  依赖: HtmlWidget(flutter_widget_from_html_core) / PageView / pdfrx PdfPageView / HtmlWidget 离屏测量列 │
│                                                                    │
│  SettingsScreen           AiConfigScreen                          │
│  ──────────────           ──────────────                          │
│  - SettingsService        - SettingsService                       │
│  + 主题/语言/书库内联设置 - AIService                             │
│                           - LogService                            │
│                           + _testConnection()                     │
│                           + _fetchModelsForCurrentProvider()      │
│                           + _saveConfig()（保存前探测/复用视觉结论）│
└──────────────────────────────────────────────────────────────────┘
```

```
┌──────────────────────────────────────────────────────────────────┐
│                 PDF OCR (扫描版逐页识别)                            │
├──────────────────────────────────────────────────────────────────┤
│  PdfOcrService (单例)                                             │
│  ─────────────────                                                │
│  + isAvailable (getter)     ← AIService.supportsVision（配置结论）  │
│  + ensureBookOcr()          ← ChapterScreen._ocrChapterText()      │
│  + chapterText()            ← 拼接章节页码范围缓存                  │
│  + readCachedPageText()     ← books/{bookId}/ocr/page-XXXX.txt     │
│  - _ocrPage() / _renderPagePng()                                   │
│      文本层优先；否则 pdfrx 渲染 1600px 宽 PNG → AIService.ocrImage() │
│  依赖: pdfrx / image / AIService / FileStorageService / StorageConfig │
└──────────────────────────────────────────────────────────────────┘
```

---

## 十、更新记录

| 日期 | 更新内容 |
|------|----------|
| 2026-12-02 | 列表标记间距 — `SvgAwareWidgetFactory` 覆写 `buildListMarker`，给 `ul` 圆点 / `ol` 序号外层加 6px 右内边距（fwfh 默认标记与正文仅 5px），标记按外框宽度整体左移、正文起始位置不变；分页测量与真实渲染共用同一工厂，页内与滚动阅读表现一致；`flutter analyze lib` 无告警、`paged_reading_view_test` 与 `chapter_screen_test` 共 39 个用例通过 |
| 2026-11-30 | 窗口状态合并进 settings.json — ①新增 `WindowState` 模型（left/top/width/height/maximized，`fromJson` 缺失或尺寸非法返回 null），`AppSettings` 新增可空 `windowState` 字段随 `settings.json` 持久化；②`SettingsService` 新增 `windowState` getter 与 `saveWindowState()`，仅退出时写盘一次；③`main.dart` 删除 `window_state.json` 读写与 `_SavedWindowState`，`initDesktopWindow()` 改从 `SettingsService().windowState` 恢复（数据不可用/显示器不可见时按默认尺寸与位置启动），`_saveWindowState()` 写入设置并保留最大化前的普通窗口尺寸；`main()` 调整为先初始化 LogService、SettingsService，再 `initDesktopWindow()`；④`StorageConfig` 目录注释移除 `window_state.json`，旧文件不再使用（不做迁移）；`flutter analyze lib` 无告警、507 个测试通过 |
| 2026-11-30 | 视觉能力实测并为扫描版 OCR 加 AI 文字基础 — ①`AiSettings` 新增可空 `visionSupported`（`null`=未探测），随 `settings.json` 持久化，原模型名判断改为兜底 getter `visionByModelName`；②`AIService.probeVisionSupport(settings)` 生成一张含固定文字「ZX81」的 160×64 PNG，发一次最小多模态请求：200 且答案命中 → true，4xx 明确拒绝图片或答案不符 → false，网络异常/5xx → null；`ensureVisionCapabilityProbed()` 为旧配置补测一次（失败才用模型名兜底）并写回配置；③`AIConfigScreen._saveConfig()` 按「服务商+模型+baseUrl」查找当前/已保存配置的结论，命中直接复用，否则探测后随配置保存，同一组合只探测一次；`main.dart` 启动后对缺少结论的旧配置异步补测；④`supportsVision` 只读配置保存的结论，书籍侧不再探测；⑤新增 `PdfOcrService`：按页优先复用文本层，否则 pdfrx 渲染为 1600px 宽 PNG 交视觉模型 OCR，结果缓存到 `books/{bookId}/ocr/page-XXXX.txt`；`ensureBookOcr()` 优先识别当前章节页再处理整本、已缓存页跳过、按整本页数回调进度、支持取消；⑥`ChapterScreen` Tab 条件改为「AI 已配置且（非扫描版或配置结论支持看图）」，扫描版打开缩写/译文 Tab 时先 OCR（`_buildOcrProgressView` 进度提示），OCR 文本作为缩写（`_ensureTextContentThenAbbreviate`）与译文（`_ensureTranslation`）的共同基础，缩写生成后写回原缓存；新增 `vision_probe_test`（本地 HTTP 模拟答对/答错/拒绝图片/500/不可达/无效配置）与阅读页 Tab 用例，`flutter analyze lib` 无告警、507 个测试通过 |
| 2026-11-30 | 扫描版 PDF 显式标记 — ①`Book` 新增可空字段 `isScanned`（`null`=未检测），随 `metadata.json` 持久化；②`BookFormatParser` 新增 `detectIsScanned(filePath)`：`PdfParser` 均匀采样最多 8 页文本层（`scannedSampleIndexes` / `isScannedFromPageTexts`，平均每页非空白字符 < 10 判定为扫描版，异常返回 null 不缓存），`EpubParser` 返回 null（文本格式不适用）；③`BookScreen._loadChapters()` 首次解析时并行调用 `_detectScannedIfNeeded()`，仅 PDF 且未记录结果才检测并写回书籍 JSON，`_startReading()` / `_openChapter()` 打开阅读前等待检测完成；④`ChapterScreen.initState` 的 Tab 显示条件改为「AI 已配置且非扫描版」，扫描版与未配置 AI 一样隐藏缩写、译文 Tab，仅保留原文与目录；新增解析器纯逻辑与阅读页隐藏用例，`flutter analyze lib` 无告警、494 个测试通过 |
| 2026-11-30 | 阅读页 Tab 按 AI 配置与语言收敛 — AI 未配置时缩写与译文 Tab 一概隐藏（不依赖书籍/程序语言，即使已有缓存缩写也隐藏），只保留原文与目录；AI 已配置时，`ChapterScreen.initState` 经 `_shouldShowTranslationTab()` 把书籍语言（OPF `dc:language`，`Book.language` 随 `metadata.json` 持久化）经 `AIService.convertLanguageCodeToStandard()` 标准化后与程序语言选项（`resolveOutputLanguage`）比较，一致则隐藏译文 Tab；书籍未记录语言时，内容就绪后由 `_checkContentLength()` 触发 `_hideTranslationTabIfSameLanguageByContent()` 按正文检测一次（`detectSourceLanguage`，结果回写 `Book.language`），一致同样去掉译文 Tab；`TabController` 长度按 `2 + 缩写 + 译文` 计算，缩写/译文/目录索引经 `_summaryTabIndex`/`_translationTabIndex`/`_directoryTabIndex` 动态得出，`_setTranslationTabVisible()` 重建控制器并保持当前页，`_loadAbbreviation()` 在缩写 Tab 隐藏时跳过；新增 4 个界面用例（AI 未配置双隐藏、语言一致仅隐藏译文、语言不同显示译文、AI 配置后垂直 Tab 正常） |
| 2026-11-29 | 界面文案三语补齐（P0/P1）— ①`aiConfigScreenTitle` 中文占位「AI配置页面标题」改为「AI 配置」；②新增 24 个词条：书籍详情/空章节、阅读排版菜单（文字/行距/段距/重置）、PDF 页面适配（整页/全宽）、加载/空/错误状态、缩写与译文提示、PDF 视图错误，三语 ARB 各 92 键、键集合一致、无重复；③`ChapterScreen` 错误状态由 `String? _error` 重构为 `_ReaderErrorKind? + _errorDetail`，文案在 build 时按当前语言生成（避免在 initState 查询本地化），并补上「章节索引超出范围」；④`BookScreen`/`ChapterDirectory`/`PdfReadingView` 改为 `AppLocalizations`；⑤`pubspec.yaml` 的 `flutter_intl.output_dir` 对齐为 `lib/l10n`，由 `flutter gen-l10n` 生成，生成文件 92 个声明无缺失/重复；界面测试改用 `buildTestApp` 提供本地化，484 个测试通过 || 2026-11-29 | PDF 深色模式压暗 — PDF 页面是 pdfium 渲染的位图（白底已含在图像内，无法单独替换纸面底色），因此新增 `pdfDarkModeDimFilter(Brightness)`：深色模式对整页套 85% 亮度 `ColorFilter.matrix`（白底约变为 `#D9D9D9`，图片与底色保留轻微差异），浅色模式返回 null 不处理；整页/全宽两条渲染分支（含加载前白底占位）统一经 `_dimForDarkMode()` 包裹；新增 2 个用例，484 个测试通过 |
| 2026-11-29 | PDF 页面适配（整页／全宽）与全宽页内滚动 — ①`ChapterScreen` PDF 原文页 AppBar 的 `format_size` 按钮改为「页面适配」菜单，两个选项「整页」「全宽」（当前项显示对勾，仅在本次阅读内生效）；EPUB 与 PDF 其他 Tab 仍为文本排版菜单；②`PdfReadingView` 新增 `PdfPageFitMode{contain,width}`：整页沿用 contain 居中；全宽按窗口宽度等比缩放（`pdfPageHorizontalSpan` 支持两套几何），每页独立 `ScrollController` + `NeverScrollableScrollPhysics`，页面高于窗口时页内纵向滚动，切换适配方式时释放旧滚动控制器；③全宽下滚轮、↑↓、PgUp/PgDn 改走 `_scrollVertically`（`pdfVerticalScrollTarget` 求滚动目标，PgUp/PgDn 约一屏），到达页边界不立即翻页，需继续滚动且距首次到边界超过 350ms 才翻页（`pdfBoundaryTurnDecision`：方向改变重新计时、翻页或离开边界后重置），避免快速滚动时突然跳跃翻页；整页下这些输入仍为翻页；←→ 与点击左/右 1/3 两种模式都翻页；④适配方式持久化到 `settings.json`（`AppSettings.readerPdfFitMode` + `SettingsService.pdfPageFitMode` 通知与 `setPdfPageFitMode`，启动时恢复）；⑤`pdf_reading_view_test` 新增宽度适配几何、页内滚动、边界防误翻用例，482 个测试通过 |
| 2026-11-29 | 解析器重复抽取与注释规整 — ①`BookFormatParser` 所在文件新增 `bookTitleFromFilePath()`（去扩展名并把 `_`/`-` 转空格），EPUB/PDF 原两套书名推导统一（PDF 原实现无扩展名时会抛错）；②`EpubParser` 新增 `_findArchiveFile()` 合并原先三套 archive 匹配规则（`_findHtmlFile`、合并章节内联匹配、`_getChapterHtmlFromArchive` 的 8 条件），新增 `_findOpfFile()` 合并 `_parseOpfFile`/`_getSpineHtmlHrefs`/`_readUniqueIdentifier` 三处 OPF 查找，`_parseNavigationFile()` 的 NCX 分支改为复用 `_extractChapterInfosFromNcxArchive()`；③`StorageConfig.saveCover(bookId, bytes, extension)` 合并 EPUB 两处、PDF 一处封面写盘；④修复真实缺陷：PDF `getChapterContent()` 异常路径不释放文档（改内层 try/finally）、EPUB spine `idRef` 为空时 `contains('')` 恒真导致所有 spine 项映射到首个文件；⑤纠正 PDF `getChapterContentMerged` 「PDF 无子章节」的过时注释（书签大纲会产生子章节，顶层页码已覆盖）；`flutter analyze lib` 无告警、472 个测试通过 |
| 2026-11-29 | PDF 分层阅读改造 — ①`PdfParser._readChapters()` 优先用书签大纲生成章节（`document.loadOutline()` → `chaptersFromOutline()`：多级、同层同页去重、无 dest 节点保留并提升子节点、顶级章节 endPage=下一顶级-1、子章节 endPage=下一个更深或同级节点-1），无大纲回退文本探测（`chaptersFromPageTexts()`：页首 6 行 5 条正则、扫描版/单页退化为单章「全文」、前置章节占 1 页起、区间严格不重叠）；②新增 `lib/widgets/pdf_reading_view.dart`：`PdfReadingController`（1 基全书页码、`jumpToPage` 未就绪挂起、`update` 通知）与 `PdfReadingView`（`AutomaticKeepAliveClientMixin`，文档只打开一次，`quantizedPdfPageSize()` 整页 contain + 5% 量化，PageView 按全书页码翻页，方向键 / 滚轮（180ms 节流）/ `ClampingScrollPhysics` + 12px 越界，底部「当前页 / 总页数」）；③`ChapterScreen` PDF 分支：`_initializePdf`/`_loadPdfChapters`/`_syncPdfChapter`/`_onPdfPageChanged`/`_jumpToPdfChapter`/`_ensureTextContent`（译文 Tab 先按当前页所属章节提取文本），保存位置与进度改按全书页码（`pdfReadingPositionFor`/`pdfReadingProgress`），删除 `PdfDocumentViewBuilder` 与底部 `<` `>`；④修复点击翻页失效：此前按整个视图宽度三等分，而页面整页 contain 居中后宽度仅约视图 1/3、几乎全落在中间死区；改为 `pdfPageHorizontalSpan()` 计算页面实际显示范围 + `pdfClickTurnDelta()` 按页面左/右 1/3 翻页、页面外留白按所在侧处理（仍用原始指针 down/up + `kTouchSlop` 判点击）；⑤`BookScreen` PDF 续读按全书页码恢复、子章节按自身 startPage 定位；新增 `pdf_parser_outline_test`、`pdf_reading_view_test`，472 个测试通过 |
| 2026-11-28 | 目录图片项通用插入为独立页 — `EpubParser._readChapters()` 用 `_injectImageTocEntries()` 扫描目录页（首个顶层章节 HTML），把指向图片的目录项注入为 level 0 合成章节，位置在「前一个可匹配章节之后、无则最前」，即上一项末页与下一项首页之间；`getChapterContent(Merged)` 对图片章节返回 `_renderImageChapterPage()` 单图页（带 `data-zhidu-image-page` 标记）；分页层用 `isImagePageBlocks()/imagePageResult()` 显式认定「1 图片条目 = 1 页」并跳过测量（`BookPaginator._finishImagePage()`、`PagedReaderController` 短路），与图片像素尺寸无关，避免页码/顺序错乱；`PagedReadingView._buildPageContent()` 识别图片页标记并以 `Image.memory(fit:contain)` 等比填充整页；图片即普通章节，参与分页/翻页/页码/目录跳转；`getOpeningContent()` 界定前置页时跳过图片章节（改用首个 HTML 章节比较 spine，避免整本书被当成开头页导致重复），新增首项/中间项注入、封面跳图页、目录首项为图片时返回 null 用例，438 个测试通过 |
| 2026-11-28 | 修复目录章节重复出现 — `EpubParser.getOpeningContent()`：当 spine 首文件即第一个章节（无真正前置页）时返回 `null`（此前回退把首文件当作开头页、并按 `frontMatter` 缩小字号，导致第一章首页向前翻回到重复目录）；`BookScreen` 自动回退第一章，`BookPaginator` 对 index=-1 的 null 结果跳过不占页码；解析器用例改为断言返回 null |
| 2026-11-28 | 阅读页支持点击链接跳章 — `PagedReadingView` 新增 `onLinkTap`（HtmlWidget `onTapUrl`），点中链接置标记，「点击左右 1/3 翻页」延后到微任务，链接优先于翻页；`ChapterScreen` 新增 `_onLinkTap`：按当前章节文件解析相对 href（`../`、`#anchor`、绝对路径），在完整章节列表中按「文件+锚点」匹配，子章节定位到标题所在页；目录点击与正文链接共用 `_gotoChapterNode`；分页原文与滚动原文启用，缩写/译文不启用；新增「链接优先于翻页」「目录链接跳章」用例，435 个测试通过 |
| 2026-11-28 | 章节内标题链接回到目录对应条目 — 章节标题常以 `text00000.html#tocN` 链回目录，此前只匹配到文件、忽略锚点、总落到目录第一页；新增 `BookFormatParser.getAnchorText()`（EPUB 按 id 取元素文本，PDF 返回 null）；`_onLinkTap` 在「文件命中但锚点不匹配子章节」时经 `_gotoChapterAnchor()` 按锚点 id 取文本，再用 `PagedOpenTarget.atAnchor(文本)` 定位（同章 retarget、跨章携带 anchor）；锚点命中子章节仍优先；新增解析器用例，439 个测试通过 |
| 2026-11-29 | 翻页键扩展（EPUB + PDF）— `PagedReadingView._onKey` 与 `PdfReadingView._onKey` 在 ←/→ 基础上新增 ↑/↓、PgUp/PgDn：↑ 与 PgUp 向前翻页（-1），↓ 与 PgDn 向后翻页（+1）；扩展分页视图键盘用例，472 个测试通过 |
| 2026-11-28 | 修复目录页链接深色不可读与源码外露 — ①`EpubCssEngine` 新增 `_normalizeLinkColors()`：移除 `<a>` 及其后代内联样式中的 `color`，交由 fwfh 按主题取链接色（`colorScheme.primary`），修复书籍 `a{color:#0000CC}` 在深色模式下无法辨认的问题；②`EpubParser._extractChapterByAnchor()` 修正锚点回溯：定位到起始标签 `<` 后需再回退一格把 `<` 包含进片段，此前片段以标签名开头（如 `a href="...">封面`），被当作纯文本渲染出 `a href=...&gt;封面` 源码；新增解析器与 CSS 引擎回归用例 |
| 2026-11-28 | 原书排版起步值与重置 — 新增 `ReaderTypography` 与 `BookFormatParser.getReaderTypography()`（EpubParser 探针 HTML + EpubCssEngine 读取书籍 CSS 字号/行距/margin-bottom；PdfParser 返回 null）；`BookScreen` 并行解析后传 `ChapterScreen.bookTypography`（缓存命中时后台补充）；全局为默认值时以原书排版起步；三项改为可空「全局覆盖值」，`+/-` 写入覆盖跨书生效，「重置」按项清除覆盖并回到原书值（未定义回退 21/1.6/0.8），旧配置中等于默认值的值按未覆盖迁移 |
| 2026-11-28 | 阅读页排版设置菜单 — AppBar 新增 `format_size` 按钮（`MenuAnchor`），三组「文字/行距/段距」各含 +/-/重置；新增 `readerLineHeight`(1.6)、`readerParagraphSpacing`(0.8) 设置项与 notifier/setter；`ChapterScreen` 监听设置变化后更新 `_contentTextStyle`，调用 `PagedReaderController.updateTypography` 与 `BookPaginator.updateTypography`，并以 `open(animate:false)` 保留当前页原地重新分页（不播放跨章过渡） |
| 2026-11-28 | 配色主题化修复 — ①阅读页 AppBar 标题显式取 `appBarTheme.foregroundColor`（`textTheme` 自带 onSurface 色导致浅色模式标题变黑）；②页码、加载/错误/空状态/翻译提示、Tab 未选中与分隔线、书架空状态、默认封面、详情页出版信息、AI 配置提示框等写死颜色改为 `colorScheme` 语义色；③`accentColor` 统一为深橙 `#FF5722`（FAB 与阅读按钮同色），新增 `dangerColor` 深红 `#B71C1C`（封面删除按钮），清空书架确认按钮改用主题 error 色 |
| 2026-11-27 | 阅读字号统一相对化 — 新增 `AppSettings.readerFontSize`（默认 21，`SettingsService.readerFontSize` + `setReaderFontSize()`，暂无 UI）；阅读页字号全部由基准字号推导：正文、竖排（×0.86）、底部页码（×0.57）、开头页目录（`font-size: 0.76em`、缩进 `1em/级`，改为相对单位不再写死 px）；章节列表用 `textTheme.bodyLarge` 派生，阅读/书架/设置页固定 `fontSize` 改为主题文本样式，仅 `app_theme.dart` 保留字号定义 |
| 2026-11-27 | 修复窗口状态恢复 — ①最大化退出后重进被还原成普通窗口：Windows runner 首帧回调 `Win32Window::Show()` 原用 `SW_SHOWNORMAL`，会把 Dart 已恢复的最大化状态还原，改为 `SW_SHOW`；`initDesktopWindow` 改为「先最大化再 show」，显示后再确认一次最大化（避免普通窗口闪现）；②最小化退出后重进回到默认位置：最小化时 `getBounds()` 返回任务栏图标坐标，`_saveWindowState` 改为最大化/最小化时取 `_lastNormalBounds`、其次上次文件中的尺寸，并校验矩形可用后才写入；`flutter analyze lib` 无告警、`flutter build windows --debug` 通过 |
| 2026-11-27 | 开头页目录排版 + 详情页进入流畅性 + 窗口状态恢复 — ①`EpubCssEngine.render(html, frontMatter: true)` 只调整目录条目：`_normalizeTocEntries()` 处理「内容全为链接的块级元素」，字号统一 16px、行高 1.8，行首空格/`&nbsp;` 换算为 `margin-left` 分级缩进（2 个空白≈16px 一级）；`_applyReaderTypography` 跳过这些条目，避免统一 2em 首行缩进抹平层级；版权页等非链接文字不变；开头页 rem→px（根字号 16）以兼容 fwfh 不支持 rem；②`EpubParser.getChapters()` 改用 `Isolate.run` 后台解析（isolate 内重建解析器），避免进入书籍详情页转场期间阻塞 UI；`BookScreen` 新增章节内存缓存（`bookId|filePath`），出版信息补充后置；③`main.dart` 新增窗口状态持久化（见下一条修复）；`flutter analyze lib` 无告警、425 个测试通过 |
| 2026-11-27 | 全书页码 + 后台一次性分页 — ①新增 `lib/widgets/html_pagination.dart`：把「HTML → 块列表 → 按测量高度累积切页」抽成 `buildHtmlBlocks`/`paginateBlocks`/`pageIndexForBlock`/`HtmlMeasureColumn`，分页阅读与后台分页共用同一算法与测量列，保证两套页码一致；②`PagedReaderController` 新增 `openPages(pages, target)`（直接采用后台页列表、不做测量）、`replacePages(pages)`（尺寸重排后按页起始块原地换页、保持位置）、`reportLayout(w,h)` + `onLayout` 回调（把可用几何尺寸上报父级）、`bookPaging`（`BookPageInfo`，页码指示据此显示全书页码；前缀未知时回退章节内页码）、`pageStartBlocks`/`blockTexts` getter；打开/换页期间用 `_updating` 暂停通知，避免父级在「章节已切换但页列表尚未替换」的中间态读到旧页；③新增 `lib/widgets/book_paginator.dart`：`BookPaginator` 进入阅读页/尺寸变化后在后台逐章测量并缓存（`loader(index)` 取 `RenderedContent`，含开头页 index=-1），优先级为「当前章 → 下一章 → 上一章 → 当前章之前的章节（拼出页码前缀）→ 其余」，`adopt()` 回填控制器测量结果避免重复测量，`provideContent()` 复用已解析内容，`configure(w,h, exclude:)` 尺寸变化整体失效重排；`BookPaginatorHost` 作为离屏测量列挂在阅读页 Stack 顶层（切 Tab 不销毁）；④`ChapterScreen` 接线：`_onReaderLayout` 驱动后台重排、`_onPaginatorChanged` 刷新页码并在尺寸重排后替换可视章节页列表、`_navigateToChapter` 命中缓存时直接 `openPages`（跨章不再现场测量，减少闪动/等待）、`_adoptVisibleChapter` 回填；底部页码改为全书页码；⑤`reader_flow_test` 改写为全书页码断言（相邻页 ±1、跨章末页/首页往返），新增 `book_paginator_test`（优先当前章、前缀就绪判断、adopt 不重复测量、尺寸变化重排）；`flutter analyze lib` 无告警、422 个测试通过 |
| 2026-11-27 | 修复跨章回退跳动 + 开头页可回退 — ①`PageView` 改用 `ClampingScrollPhysics`：越界时页面不再随拖动位移，跨章瞬间旧页快照与画面位置一致，消除「从章节首页向前翻，原首页在屏幕上跳动一次」；越界改为累计 `OverscrollNotification` 超过 12px 才翻章（保留 Bouncing 平台的 `ScrollUpdate` 越界 pixels 判定）；②`ChapterScreen` 新增 `_showingOpening` 把开头页（封面/目录/版权等未列入章节的前置页）作为第一章之前的独立位置：`_onReaderBoundary` 在第一章首页向前翻时经 `_openOpeningPage(lastPage: true)` 回到开头页末页，开头页末页向后翻进入第一章（不再跳过第一章），开头页首页向前翻无操作；开头页优先复用 `BookScreen` 传入的 `openingContent`，否则按 `getOpeningContent()` 解析；③阅读位置以 `lastChapterIndex = -1` 表示开头页，`BookScreen._startReading()` 区分 `-1/0/>0/null`；④点击左右 1/3 改由原始指针 down/up 判定（位移 ≤ `kTouchSlop`）：`<a>` 链接自带的 `GestureDetector` 会抢走点击，导致目录页无法点击翻页；⑤新增用例「越界拖动时页面不位移」「第一章首页向前翻回到开头页末页」「开头页首页向前翻无变化 / 向后翻进入第一章」，`flutter analyze lib` 无告警、420 个测试通过 |
| 2026-11-27 | 修复真实运行中的翻页错乱/白页/首页无法后退 — ①`PagedReadingView` 当前页层始终包在同一层级 `SlideTransition`，过渡结束不再重建 PageView（否则回到第 0 页，向前翻章落在上一章末页会显示成首页并导致后续翻页跳错章）；②旧页过渡层去掉不透明 `ColoredBox`，避免与阅读区底色不一致造成白页闪块；③滑动越界方向修正（负=越过开头→上一章、正=越过末尾→下一章），并为 `BouncingScrollPhysics` 增加越界 pixels 判定（12px 阈值），修复首页/末页滑动只回弹；④过渡完成用 PageView 实际页码校正控制器；新增 `test/screens/reader_flow_test.dart` 用真实 EPUB + 1280×800 驱动 ChapterScreen 实测页码落点，417 个测试通过 |
| 2026-11-27 | 分页阅读状态收敛重构 — 新增 `lib/widgets/paged_reader_controller.dart`（`PagedReaderController extends ChangeNotifier`）：统一持有章节 HTML、块列表、页列表、当前页、待定位目标（`PagedOpenTarget`：首页/末页/指定页/锚点）与跨章过渡；`open(html, target)` 为唯一打开入口，`turnPage(±1)` 为唯一翻页入口（点击左右 1/3、键盘、滚轮、overscroll 全部走同一条路径），章内翻页与跨章共用同一页列表模型（章节只是分段，边界经 `onBoundary` 打开相邻章节）；状态收敛为「测量中 `isMeasuring` / 定位中 `isPositioning` / 过渡中 `exitingBlocks` 非空」三个；`PagedReadingView` 重写为纯视图（渲染页与旧页过渡层、离屏测量列、输入转发），`ChapterScreen` 删除 `_pagedController/_pagedCurrentPage/_pagedTotalPages/_startAtLastPage/_initialAnchor/_positionToken/_initialPagedPage` 与 `_onPagedPageChanged` 双向同步，改为 `_reader.open(...)` 表达意图 + 监听控制器按页保存位置；续读、目录锚点、PDF/竖排分支行为不变；分页视图测试改写并新增「章首页向前翻落上一章末页」「点击/方向键/滚轮统一入口」「同章 retarget」用例，`flutter analyze lib` 无告警、412 个测试全部通过 |
| 2026-11-27 | 修复跨章滑动过渡引入的翻页跳转错乱 — ①`PagedReadingView.didUpdateWidget(htmlChanged)` 复位 `_slideController.value = 0`：过渡结束后 controller 停在 1.0，下次切章的旧页快照会按 1.0 渲染（整体平移到屏幕外），新章测量期间白屏、过渡开始时才突然弹回；②快照清理改由 `_slideController.addStatusListener(completed)` 驱动，不再依赖 `TickerFuture.whenComplete`（动画被 `stop()` 中断时 TickerFuture 永不完成，`_frozenBlocks` 会残留并永久盖住新章）；③新增 `_positioning`（=`_pageViewHidden`）输入锁，`_prevPage`/`_nextPage`/`_onScrollNotification` 在定位完成前忽略输入：此时 PageView 以 Opacity(0) 隐藏、页码仍是上一章遗留值，点击会作用于看不见的新页而误跳章；④`ChapterScreen` 新增 `_switchingChapter`，`_navigateToChapter()` 在上一章内容加载完成前忽略新的翻章请求（此前加载期间连点右侧会依据旧章页码再跳一章、跳过整章），由 `_loadChapterContent().whenComplete` 复位；⑤新增回归用例「连续切章时旧页快照仍显示在屏幕内（过渡进度已复位）」「切章定位完成前点击右侧不触发跨章（防跳过整章）」 |
| 2026-11-26 | 代码审核清理 + 删除 `PdfReaderScreen` — 删除未被应用流程调用的 `lib/screens/pdf_reader_screen.dart` 及其测试（PDF 阅读实际由 `ChapterScreen` 内置 `PdfDocumentViewBuilder` 处理），同步更新类图、章节原文 Tab 说明与依赖关系；清理恒真分页开关、重复 HTML 渲染、未使用参数与冗长/过时注释，`flutter analyze lib` 无告警 |
| 2026-11-26 | 跨章翻页改为滑动过渡 — `PagedReadingView.didUpdateWidget(htmlChanged)` 先把当前页冻结为 `_frozenBlocks`（新章测量期间继续显示旧页），新章分页稳定后 `_finalizePosition` 播放 260ms 过渡：旧页向反方向滑出、新章滑入（`_slideDirection` 决定方向）；新增 `_slideController`（SingleTickerProviderStateMixin）与 `_buildPageContent()` 共用单页版式 |
| 2026-11-26 | 移除底部大翻页按钮、新增滚轮翻页 — `ChapterScreen` 删除 `<<`/`>>`（及 `_prevPageOrChapter`/`_nextPageOrChapter`/`_isPagedOriginalView`/`_hoverPrev`/`_hoverNext`），`_buildNavigationButtons()` 仅 PDF 原文保留 `<`/`>`；`PagedReadingView` 用 `Listener.onPointerSignal` 处理 `PointerScrollEvent`（下滚下一页、上滚上一页，边界跨章，180ms 节流） |
| 2026-11-26 | 修复续读定位失效 — `PagedReadingView._finalizePosition()` 原在分页稳定后读 `widget.initialPageIndex`，此时父级已把一次性页码清空并改传 `_pagedCurrentPage`(0)，导致跳首页。改为 `_pendingPageIndex` 在 `initState`/`didUpdateWidget(htmlChanged)` 固化目标页、定位后清空；`test/screens/chapter_screen_test.dart` 新增续读定位回归用例 |
| 2026-11-26 | 清理 metadata.json 冗余字段 — 删除 `Book.currentChapter`（仅写不读，位置语义已由 `lastChapterIndex` 覆盖），同步移除 `copyWith`/`toJson`/`fromJson`/`saveReadingPosition` 及相关测试引用；旧文件残留键由 `fromJson` 忽略，下次写入自动消失 |
| 2026-11-26 | 修复页码保存为 0（续读失败根因）— 依据 `metadata.json`（`lastChapterIndex:1`、`lastPageIndex:0`）定位：`TabBarView` 的 `PageView` 销毁远离当前页的子页，切到缩写/译文/目录再回原文时 `PagedReadingView` 重建、`_currentPage` 归零并通过 `onPageChanged` 把 `ChapterScreen._pagedCurrentPage` 覆盖为 0，退出即保存 0。修复：`PagedReadingView` 加 `AutomaticKeepAliveClientMixin`（`wantKeepAlive=true`，`build` 调 `super.build`）；`initialPageIndex: _initialPagedPage ?? _pagedCurrentPage` 支持同内容重建回位；`_navigateToChapter()` 重置 `_pagedCurrentPage/_pagedTotalPages`；开头页分支首帧后清空 `_initialPagedPage` |
| 2026-11-26 | 阅读位置持久化加固 — 新增 `BookService.saveReadingPosition(bookId, chapterIndex, pageIndex, progress:)`：按 id 从内存书籍列表取权威记录（不再依赖调用方可能过期的 Book 快照），并同时写入 `readingProgress`（已读章节 + 章内页占比）；`ChapterScreen._saveReadingPosition()` 改用该接口并输出日志。字段含义：`currentChapter` 历史字段（现与 `lastChapterIndex` 同步写入）、`readingProgress` 全书进度（书架进度条）、`lastChapterIndex` 上次阅读顶层章节、`lastPageIndex` 上次阅读页码（0 起）。位置写入 `books/{bookId}/metadata.json`，`books_index.json` 仅存 id/书名/作者/格式/路径/addedAt |
| 2026-11-26 | 修复续读位置不准 — `BookScreen._startReading()` 先用 `BookService().getBookById()` 刷新 `_book`（本页缓存可能是进入阅读前的快照，导致再次点「阅读」读不到新进度而退回全书首页）；首章进度改由 `_openOpening(initialPagedPage:)` 恢复，保证与首次阅读的文档一致；`ChapterScreen` 翻页后 2s 防抖 `_scheduleSaveReadingPosition()` + `_savedChapterIndex/_savedPageIndex` 去重写入 |
| 2026-11-26 | 书架续读 — `Book` 新增 `lastChapterIndex`/`lastPageIndex` 并持久化；`ChapterScreen._saveReadingPosition()` 在翻章与 `dispose` 时保存位置；新增 `initialPagedPage` → `PagedReadingView.initialPageIndex` 恢复页码。入口：书架点击进入书籍详情，详情页「阅读」`_startReading()` 在有 `lastChapterIndex` 时调 `_resumeReading()` 续读，否则从全书首页开始；章节点击逻辑不变 |
| 2026-11-26 | 阅读页新增「目录」Tab — `ChapterScreen` 垂直 Tab 扩为 4 个（原文/缩写/译文/目录），第 4 个显示全书章节树；新增 `lib/widgets/chapter_directory.dart`（`BookCover` + `buildChapterTiles` + `ChapterDirectory`），书籍详情页与阅读页目录 Tab 复用同一套封面/列表代码；`_jumpFromDirectory()` 点击原地跳章（子章节带 `initialAnchor` 定位标题所在页），同章内点击通过 `PagedReadingView.positionToken` 递增触发重定位，并 `animateTo(0)` 切回原文 |
| 2026-11-26 | 章节列表全层级可点击 — `BookScreen._buildChapterList()` 取消「仅 level==0 可点」，0/1/2 级目录均可跳转；`_openChapter()` 用 `_topLevelChapterOf()` 解析子章节所属顶层章节，并传 `initialAnchor`（子章节标题）→ `ChapterScreen` → `PagedReadingView`，分页稳定后 `_pageForAnchor()` 按块纯文本（忽略空白）定位到标题所在页；`ChapterScreen` 首次加载后清空锚点避免翻章重复定位 |
| 2026-11-26 | 修复合并章节丢失正文 — `ChapterScreen` 新增 `_allChapters` 保存完整章节列表（含子章节），`_loadChapterContent()` 改用它调用 `getChapterContentMerged()`。此前 `_chapters` 被过滤为仅 `level==0` 并作为合并入参，导致 `_collectChapterGroup` 立即遇到下一个顶层章节而只返回顶层章节自身，子章节所在文件的正文整段丢失（如《三国配角演义》「街 亭」仅剩 3KB 标题页，合并后应为 346KB，含「街亭败战」「马谡入狱」等） |
| 2026-11-21 | 分页阅读翻页导航完善 — ① 修复跨章闪动：翻回上一章（`startAtLastPage`）不再「先首页/中间页再末页」，`PagedReadingView` 分页稳定后由 `_finalizePosition()` 定位目标页（翻上一章为末页、翻下一章/初始为首页），期间用 `_pageViewHidden`（Opacity 隐藏）避免闪动；② 翻页入口统一：`PagedReadingView` 新增 `onPrevChapter`/`onNextChapter` 回调，点击左右 1/3 与键盘 ←/→ 到达章节边界即跨章（与底部大按钮一致）；③ 滑动跨章：`PageView` 改用 `BouncingScrollPhysics` + `NotificationListener` 监听 overscroll，滑到末页/首页继续滑动即跨章，`_crossChapterTriggered` 防重复触发 |
| 2026-11-20 | EPUB 显示能力改进 — ① 渲染器替换：`flutter_html` → `flutter_widget_from_html_core`（`HtmlWidget`），CSS 内联重写为 `EpubCssEngine`（csslib 解析 + cascadia 选择器匹配 + !important/特异性/源顺序级联）；② 字体嵌入：`@font-face` 提取 + SHA-1 反混淆 + `FontLoader` 运行时注册；③ 图片完善：`background-image` 转 data URI、SVG 封面转 `<img>`、保留尺寸；④ 竖排：检测 `writing-mode: vertical-rl/lr`，用 `tategaki` 的 `VerticalText` 渲染；⑤ 分页阅读：新增 `PagedReadingView`（TextPainter 切页 + PageView），设为 EPUB 横排原文默认模式（滚动为可选，切换入口后续放设置项）。`BookFormatParser.getChapterContentMerged`/`getOpeningContent` 返回值改为 `RenderedContent`（html + fonts + isVertical + plainText），新增 `RenderedContent`/`EmbeddedFont` 模型 |
| 2026-11-19 | 阅读/章节页重构 — ① 删除 AI 缩写预处理与生成：SummaryService 删除 `generateSingleSummary`/`generateSummariesForBook`/`_generateBookSummaryFromChapters`/`Semaphore`/`registerBookStreamingCallback`/`init`/`dispose`，保留译文生成与缩写/译文读写缓存；BookScreen 删除后台预生成 `_startPreGeneration` 与全书摘要 Tab；ChapterScreen 删除「生成缩写」按钮与 `_ensureAbbreviation`，缩写改为 `_loadAbbreviation` 仅读缓存。② 阅读按钮跳转第一页：`BookFormatParser` 新增 `getOpeningContent`，`EpubParser` 实现（spine 首文件 + CSS/图片内联 + SVG 封面转 `<img>`），`PdfParser` 返回 null。③ 章节 Tab 重排为 原文/缩写/译文 且默认进入原文。④ 翻章改为原地渲染 `_navigateToChapter`（不再 `Navigator.pushReplacement`），保留旧内容后台加载无闪动、滚动重置到顶部。⑤ 翻页按钮样式（放大、透明度、悬停变色、单箭头图标） |
| 2026-11-18 | 打开书籍自动本地化文件 — `BookService.ensureBookFileLocal()` 判断书籍 `filePath` 是否位于应用存储目录，非本地（如 Calibre 书库）则复制到 `books/{bookId}/book{ext}` 并更新 `filePath` 持久化；`BookScreen._loadChapters()` 解析前先调用，后续解析使用本地副本 |
| 2026-11-17 | 书架排序返回刷新 — `BookCard` 新增 `onOpened` 回调，从书籍详情返回时若排序为「最近阅读时间」则刷新书架重排（`_openBook` 返回后经回调通知 `_HomeScreenState`，仅 `_sortType == BookSortType.lastRead` 时 `setState`） |
| 2026-11-17 | 书架排序功能 — 新增 `BookSortType` 枚举（最近阅读/加入时间/书名/作者 × 升序/降序共 7 种）；`AppSettings` 新增 `bookshelfSortType` 字段持久化；`SettingsService` 新增 `bookshelfSortType` ValueNotifier + `setBookshelfSortType()`；HomeScreen 新增排序按钮（AppBar 设置按钮左侧），`_sortedBooks()` 按排序方式排序、初始值从 SettingsService 读取 |
| 2026-11-17 | 阅读进度追踪：`totalChapters` 首次解析章节后保存到 `Book` 并优先读取缓存（章节数展示无需等待解析）；`lastReadAt` 打开书籍时更新并持久化；HomeScreen 书架按 `lastReadAt` 降序排序（最近阅读在前、未读在后）。新增 `BookScreen._updateLastReadAt()`、`HomeScreen._sortedBooks()` |
| 2026-11-17 | AI/界面语言设置合并为统一「语言」设置 — `LanguageSettings` 精简为 `languageMode`+`language`（删「跟随书籍」，仅「跟随系统/用户自选」）；`resolveOutputLanguage`/`needsTranslation` 简化、删除 `_detectLanguageFromMetadataAndContentWithBookId`；设置页语言 UI 合并为一组；清理 18 个 l10n 僵尸 key |
| 2026-11-17 | 首页书架 UI 优化 — 移除底部状态栏（书籍总数移至 AppBar 标题括号内，搜索时显示命中/总数）；搜索框提示改"搜索书名/作者"、删除 l10n `bookCount`；卡片比例改 3:4.5；封面改 `fitWidth + topCenter`（竖/横封面均不裁左右）；书名/作者叠加封面底部半透明条；封面右上角格式徽章；书架支持键盘滚动（↑/↓/PgUp/PgDn） |
| 2026-11-17 | 删除 `docs/pseudocode/` 伪代码文档目录 — 不再维护伪代码文档，提交前规则仅保留 function_call_relationships 与 AGENTS.md 版本历史同步 |
| 2026-11-16 | Calibre 书库导入 + 首页书架优化 — 新增 `LibraryImportService`（后台导入、断点续传、refreshSignal）；导入改为 `extractBasicMetadata`（只读书名/作者/封面，不解析章节/摘要）；OPF 封面改从 `<guide>` 读；`scanCalibreOpfFiles` 跳过隐藏目录；退出 `onWindowClose` 用 `exit(0)`；首页书架网格自适应列数 + 底部状态栏 + 卡片 UI 优化 |
| 2026-11-13 | 冗余代码清理 + 注释规整 + 文档同步 — 代码侧：删除未使用 import/字段、清理冗余空安全操作符、删除死 l10n key `promptPrefaceSummary`、修复 stale 测试；文档侧：类图 UML 修复（删除 `chapterTitles`、`EpubService`/`PdfService` → `EpubParser`/`PdfParser`、删除 `fileExists()`/`getBooksDirectory()`/`getCoverPath()`、PdfReaderScreen `PdfService` → `PdfParser`、`translateHtmlStream()` → `translateContent()`、`_saveBooks()` → `_saveBooksIndex()`、`getBook()` → `getBookById()`）；`index.md` 修正章节摘要文件名 `Summary-{index}-{lang}.md` |
| 2026-05-21 | EpubService/PdfService 僵尸代码清理 + 测试同步 — EpubService 删除 8 个公共方法（extractPrefaceContent/getHierarchicalChapterList/getSectionContent/getChapterContentFromHref/getChapterHtml/getSectionHtml/getSectionsInChapter/getChapterList）及 10+ 私有依赖方法、2 个内部类（ChapterInfo/SectionInfo），1265→422 行；PdfService 删除 3 个公共方法（getChapterPages/getChapterPageRange/getPageContent）及 2 个内部类（PdfChapter/PdfPageContent 改为私有 _PdfChapter），472→189 行；同步删除 epub_service_test.pdf_service_test 中对应用例、删除 epub_parser_test/pdf_parser_test 中 extractCover 用例；更新 epub_service.md/pdf_service.md/function_call_relationships.md/index.md |
| 2026-05-21 | BookService: 删除僵尸方法 `saveBooksIndex()`（无外部调用），精简注释（434→289行，-33%） |
| 2026-05-21 | AI 语言检测：`detectLanguageFromContent` 改为 AI 识别；`detectSourceLanguage` 新增 bookId + 回写；合并 `getTargetLanguage` → `resolveOutputLanguage` |
| 2026-05-19 | fix: 删除失败 SnackBar 硬编码中文改 i18n key `loc.failed` |
| 2026-05-19 | fix: BookCard 删除检查 deleteBook() 返回值，防止 IO 失败时目录残留 |
| 2026-05-19 | HomeScreen + BookshelfScreen 合并为单层 Scaffold；删除 GlobalKey/嵌套 Scaffold/重复 BookService 实例 |
| 2026-05-19 | HomeScreen: 删除 SummaryService/LogService 依赖；BookService.deleteBook() 已自动清理书籍目录，无需单独调用 SummaryService |
| 2026-05-18 | AiConfigScreen: 新增 LogService 依赖、_fetchModelsForCurrentProvider 方法；依赖矩阵更新 LogSvc ✓ |
| 2026-05-11 | 初始版本：完整类/函数调用关系图，含新服务(TranslationService, OpfReaderService)、新模型(OpfMetadata)、OPF元数据集成流程 |