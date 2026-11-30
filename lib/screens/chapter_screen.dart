// 章节阅读界面
//
// 核心阅读界面，左侧垂直 Tab 提供 原文 / 缩写 / 译文 / 目录 四个视图：
// - 原文：EPUB 横排走分页渲染、竖排走 tategaki，PDF 走 PdfReadingView 逐页渲染
// - 缩写 / 译文：只读取已缓存内容，不在本页触发 AI 生成
// - 译文：书籍语言属性与程序语言选项一致时（原文即目标语言）不显示该 Tab
// - 目录：全书章节列表，点击原地跳章

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:tategaki/tategaki.dart';
import '../l10n/app_localizations.dart';
import '../models/app_settings.dart';
import '../models/chapter.dart';
import '../models/book.dart';
import '../models/reader_typography.dart';
import '../services/ai_service.dart';
import '../services/book_service.dart';
import '../services/summary_service.dart';
import '../services/parsers/book_format_parser.dart';
import '../services/parsers/rendered_content.dart';
import '../services/log_service.dart';
import '../services/pdf_ocr_service.dart';
import '../services/settings_service.dart';
import '../widgets/chapter_directory.dart';
import '../widgets/book_paginator.dart';
import '../widgets/html_pagination.dart';
import '../widgets/paged_reader_controller.dart';
import '../widgets/paged_reading_view.dart';
import '../widgets/pdf_reading_view.dart';
import '../widgets/svg_widget_factory.dart';

/// 阅读页错误类型（具体文案在展示时按当前语言生成）
enum _ReaderErrorKind { noContentOrPath, emptyContent, indexOutOfRange, loadFailed }

/// 滚动位置锚点
class ScrollAnchor {
  /// 滚动比例（0.0 = 顶部, 1.0 = 底部）
  final double scrollRatio;

  const ScrollAnchor({
    this.scrollRatio = 0.0,
  });
}

/// 章节阅读界面 Widget
///
/// 参数说明：
/// - [bookId]: 书籍唯一标识
/// - [chapterIndex]: 章节索引（基于第一级章节列表）
/// - [chapterTitle]: 章节标题（默认值，可能被AI更新后的标题覆盖）
/// - [chapterContent]: 章节内容（可选，EPUB时可能预加载）
/// - [filePath]: 文件路径（用于重新加载内容）
/// - [chapters]: 章节列表（用于导航）
/// - [book]: 书籍对象（包含AI更新后的章节标题）
/// - [openingContent]: 书籍开头页 HTML（合并的前置页，可选，用于从开头开始阅读）
/// - [initialPage]: PDF 起始页码（可选，用于「阅读」从第 1 页开始）
class ChapterScreen extends StatefulWidget {
  final String bookId;
  final int chapterIndex;
  final String chapterTitle;
  final String? chapterContent;
  final String? filePath;
  final List<Chapter>? chapters;
  final Book? book;

  /// 书籍自身排版（字号/行距/段距）
  ///
  /// 全局设置为默认值时作为起步值，并始终作为「重置」的恢复目标；
  /// 书籍未定义的项回退应用默认值（21 / 1.6 / 0.8）。
  final ReaderTypography? bookTypography;

  final String? openingContent;
  final List<EmbeddedFont>? openingFonts;
  final bool openingIsVertical;
  final String openingPlainText;
  final int? initialPage;

  /// 初始定位锚点（子章节标题）：打开所属顶层章节后定位到该子章节所在页
  final String? initialAnchor;

  /// 初始分页页码（0 起）：恢复上次阅读位置时使用
  final int? initialPagedPage;

  const ChapterScreen({
    super.key,
    required this.bookId,
    required this.chapterIndex,
    required this.chapterTitle,
    this.chapterContent,
    this.filePath,
    this.chapters,
    this.book,
    this.bookTypography,
    this.openingContent,
    this.openingFonts,
    this.openingIsVertical = false,
    this.openingPlainText = '',
    this.initialPage,
    this.initialAnchor,
    this.initialPagedPage,
  });

  @override
  State<ChapterScreen> createState() => _ChapterScreenState();
}

class _ChapterScreenState extends State<ChapterScreen>
    with TickerProviderStateMixin {
  /// AI服务（用于语言检测与译文生成）
  final _aiService = AIService();

  /// 日志服务
  final _log = LogService();

  /// 缩写服务（用于读取已缓存缩写与译文）
  final _summaryService = SummaryService();

  /// 当前章节的缩写数据
  Chapter? _summaryChapter;

  /// 错误信息
  /// 当前错误类型与详情（错误文案在展示时按当前语言生成）
  _ReaderErrorKind? _errorKind;
  String? _errorDetail;

  /// 是否正在加载章节内容（首次进入时的整页加载）
  bool _isLoadingContent = false;

  /// 章节内容（HTML格式）
  String _content = '';

  /// 是否为竖排排版（writing-mode: vertical-rl/lr）
  bool _isVertical = false;

  /// 纯文本（段落已换行），供竖排与分页模式复用
  String _plainText = '';

  /// 分页阅读控制器（章节内容、页列表、当前页、目标位置与过渡动画全在其内）
  late final PagedReaderController _reader;

  /// 全书后台分页器（页码指示全书化、跨章直接用缓存页列表）
  BookPaginator? _paginator;

  /// 已应用到可视章节的后台分页结果版本号
  int _appliedPagesRevision = 0;

  /// 控制器当前页列表所属的章节（-1 = 开头页），用于避免把旧章页列表回填给新章
  int? _readerChapterIndex;

  /// 上次观察到的分页页码/总页数，仅在页码变化时触发位置保存
  int _observedPage = 0;
  int _observedTotal = 0;

  /// 是否正在切换章节（新章内容加载中）
  ///
  /// 加载期间屏幕上仍是旧章内容，若此时再触发翻页/跨章（用户以为没反应而连点），
  /// 会基于旧章的页码再跳一章，导致跳过整章。加载完成前忽略新的翻章请求。
  bool _switchingChapter = false;

  /// 章节标题（翻章/加载时动态更新）
  String _title = '';

  /// 当前是否显示书籍开头页（封面/目录/版权页等未列入章节的前置页）
  ///
  /// 开头页是位于第一章之前的一个独立位置：第一章首页继续向前翻回到开头页末页，
  /// 开头页末页继续向后翻进入第一章首页。此时 [_currentIndex] 仍为 0（便于复用
  /// 章节相关逻辑），阅读位置按 -1 保存，与第一章区分。
  bool _showingOpening = false;

  /// 当前章节索引（可在本页内切换章节，不触发页面路由）
  int _currentIndex = 0;

  /// 阅读位置保存防抖定时器（翻页频繁时不每次都写文件）
  Timer? _savePositionTimer;

  /// 已写入存储的阅读位置（章节/页码），用于跳过重复写入
  int? _savedChapterIndex;
  int? _savedPageIndex;

  /// Tab控制器（用于垂直Tab布局）
  TabController? _tabController;

  /// 内容是否过短（少于2000字节）
  /// 内容过短时缩写 tab 置灰
  bool _contentTooShort = false;

  /// 第一级章节列表（用于导航）
  /// 注意：只包含level=0的章节，忽略子章节
  List<Chapter> _chapters = [];

  /// 完整章节列表（含子章节）
  /// 合并顶层章节内容时必须用它：顶层章节的正文常分散在其后的子章节中
  /// （如「街 亭」的正文位于子章节「街亭败战」所在的文件），
  /// 若只传 level=0 列表，子章节会被跳过导致整段正文丢失。
  List<Chapter> _allChapters = [];

  /// PDF 阅读控制器（全书页码、目录跳转；页面渲染由 PdfReadingView 负责）
  PdfReadingController? _pdfReader;

  /// 是否正在提取当前章节的文本（PDF 原文不依赖文本，缩写/译文 Tab 懒加载）
  bool _textContentLoading = false;

  /// 扫描版 PDF 的 OCR 进度（识别整本页面，进度为全书页数维度）
  bool _ocrRunning = false;
  int _ocrDone = 0;
  int _ocrTotal = 0;

  /// OCR 任务令牌：离开阅读页或切换章节时递增以取消旧任务
  int _ocrToken = 0;

  /// 是否正在为新识别出的扫描页生成缩写
  bool _summaryGenerating = false;

  /// 译文内容（已缓存的译文）
  String? _translationContent;

  /// 是否正在翻译
  bool _isTranslating = false;

  /// 流式译文内容（实时显示AI翻译的内容）
  String _streamingTranslation = '';

  /// 目标语言代码（用于译文生成）
  String? _targetLang;

  /// 源语言代码（从书籍元数据获取）
  String? _sourceLang;

  /// 摘要语言代码（当前使用的摘要语言）
  String _summaryLang = 'zh';

  /// 译文Tab是否禁用（当书籍语言与目标语言相同时禁用）
  bool _translationTabDisabled = false;

  /// 是否显示缩写Tab
  ///
  /// AI 未配置或书籍为扫描版（无可抽取文字）时一律隐藏（即使本地已有缓存的
  /// 缩写），避免展示无法更新/无意义的内容。
  bool _showSummaryTab = true;

  /// 是否显示译文Tab
  ///
  /// AI 未配置或书籍为扫描版时一律隐藏；已配置时，源语言（书籍 OPF 的
  /// dc:language，或未记录时按正文检测）与当前程序语言选项一致时也隐藏
  /// （原文即目标语言）。
  bool _showTranslationTab = true;

  /// 是否已按正文检测过语言（书籍未记录语言时避免重复 AI 检测）
  bool _contentLanguageChecked = false;

  /// 缩写Tab在 TabController 中的索引（仅在显示时有效）
  int get _summaryTabIndex => 1;

  /// 译文Tab在 TabController 中的索引（缩写Tab隐藏时前移一位）
  int get _translationTabIndex => _showSummaryTab ? 2 : 1;

  /// 目录Tab在 TabController 中的索引
  int get _directoryTabIndex =>
      1 + (_showSummaryTab ? 1 : 0) + (_showTranslationTab ? 1 : 0);

  /// 译文滚动控制器
  ScrollController? _translationScrollController;

  /// 原文滚动控制器（EPUB格式）
  ScrollController? _originalScrollController;

  /// 当前共享的滚动锚点（用于Tab间同步）
  ScrollAnchor _currentScrollAnchor = const ScrollAnchor();

  /// 设置服务（阅读排版设置来自这里，改动后即时重排）
  final _settingsService = SettingsService();

  /// 阅读正文字号（来自设置，阅读页其余字号均由它按比例推导）
  late double _readerFontSize;

  /// 阅读行高倍数（来自设置）
  late double _readerLineHeight;

  /// 阅读段距系数（段落间距 = 字号 × 系数）
  late double _paragraphSpacing;

  /// 摘要/译文/原文通用的正文文本样式
  late TextStyle _contentTextStyle;

  /// 竖排正文相对正文字号的比例
  static const double _verticalScale = 0.86;

  /// PDF 页面适配方式（整页 / 全宽，持久化在设置中）
  PdfPageFitMode _pdfFitMode = PdfPageFitMode.contain;

  /// 应用默认排版（书籍未定义且全局设置为默认值时使用）
  static const double _defaultFontSize = 21.0;
  static const double _defaultLineHeight = 1.6;
  static const double _defaultParagraphSpacing = 0.8;

  /// 已通过 FontLoader 注册的字体家族（避免重复加载）
  final Set<String> _loadedFontFamilies = {};

  @override
  void initState() {
    super.initState();

    // 生效排版 = 全局覆盖值 → 原书排版 → 应用默认值
    _readerFontSize = _effectiveFontSize(
        _settingsService.readerFontSizeOverride.value);
    _readerLineHeight = _effectiveLineHeight(
        _settingsService.readerLineHeightOverride.value);
    _paragraphSpacing = _effectiveParagraphSpacing(
        _settingsService.readerParagraphSpacingOverride.value);
    _pdfFitMode = _settingsService.pdfPageFitMode.value;

    _contentTextStyle =
        TextStyle(fontSize: _readerFontSize, height: _readerLineHeight);
    _settingsService.readerFontSizeOverride.addListener(_onTypographyChanged);
    _settingsService.readerLineHeightOverride.addListener(_onTypographyChanged);
    _settingsService.readerParagraphSpacingOverride
        .addListener(_onTypographyChanged);

    _currentIndex = widget.chapterIndex;
    _showingOpening =
        widget.openingContent != null && widget.openingContent!.isNotEmpty;
    _savedChapterIndex = widget.book?.lastChapterIndex;
    _savedPageIndex = widget.book?.lastPageIndex;
    _title = widget.chapterTitle;

    _reader = PagedReaderController(
      vsync: this,
      textStyle: _contentTextStyle,
      paragraphSpacingFactor: _paragraphSpacing,
      onBoundary: _onReaderBoundary,
      onLayout: _onReaderLayout,
    )..addListener(_onReaderChanged);

    if (widget.chapters != null) {
      _allChapters = List<Chapter>.from(widget.chapters!);
      _chapters = _allChapters.where((c) => c.level == 0).toList();
    }

    // PDF：页面就是固定页，不做分页，只维护全书页码；EPUB 等 HTML 书籍启用后台分页
    if (_isPdf) {
      _pdfReader = PdfReadingController(initialPage: _resolveInitialPdfPage());
    } else {
      _paginator = BookPaginator(
        textStyle: _contentTextStyle,
        paragraphSpacingFactor: _paragraphSpacing,
        chapterCount: _chapters.length,
        hasOpening: widget.filePath != null ||
            (widget.openingContent != null && widget.openingContent!.isNotEmpty),
        loader: _loadChapterRendered,
        registerFonts: _loadEmbeddedFonts,
      )..addListener(_onPaginatorChanged);
    }

    _translationScrollController = ScrollController();
    _originalScrollController = ScrollController();

    // AI 未配置时缩写与译文均无意义，一概隐藏（不依赖书籍/系统语言）；
    // 扫描版 PDF 没有可抽取的文字，但若当前模型具备看图能力，可逐页 OCR
    // 得到文字，此时仍显示缩写/译文；纯文本模型则按原规则隐藏这两项
    final aiConfigured = _aiService.isConfigured;
    final canUseAi = aiConfigured && (!_isScanned || _canOcr);
    _showSummaryTab = canUseAi;
    _showTranslationTab = canUseAi && _shouldShowTranslationTab();
    _tabController =
        TabController(length: _directoryTabIndex + 1, vsync: this)
          ..addListener(_onTabChanged);

    _initializeLanguageSettings();

    _initializeContent();
  }

  /// Tab 切换：刷新选中态、同步滚动锚点，并在进入译文Tab时触发生成
  void _onTabChanged() {
    final controller = _tabController;
    if (controller == null || !mounted) return;

    setState(() {});

    if (!controller.indexIsChanging) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _syncScrollToTab(controller.index);
      });

      if (_showTranslationTab && controller.index == _translationTabIndex) {
        _ensureTextContentThenTranslate();
      } else if (_showSummaryTab && controller.index == _summaryTabIndex) {
        _ensureTextContentThenAbbreviate();
      }
    } else {
      _captureScrollAnchor(controller.previousIndex);
    }
  }

  /// 动态切换译文Tab的显示状态
  ///
  /// TabController 的长度不可变，隐藏/显示译文Tab时需重建控制器（保持当前页）。
  void _setTranslationTabVisible(bool visible) {
    if (_showTranslationTab == visible) return;
    final old = _tabController;
    final currentIndex = old?.index ?? 0;
    final length = 2 + (_showSummaryTab ? 1 : 0) + (visible ? 1 : 0);
    final index = currentIndex.clamp(0, length - 1).toInt();
    final controller = TabController(
      length: length,
      vsync: this,
      initialIndex: index,
    )..addListener(_onTabChanged);

    setState(() {
      _showTranslationTab = visible;
      _tabController = controller;
    });

    old?.removeListener(_onTabChanged);
    // 旧控制器可能仍被本帧的 TabBarView 引用，待当前帧结束后再释放
    WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
  }

  @override
  void dispose() {
    // 取消仍在进行的扫描页 OCR 任务
    _ocrToken++;
    // 退出阅读时记录位置，下次从书架打开可直接续读
    _savePositionTimer?.cancel();
    _saveReadingPosition();
    _settingsService.readerFontSizeOverride.removeListener(_onTypographyChanged);
    _settingsService.readerLineHeightOverride
        .removeListener(_onTypographyChanged);
    _settingsService.readerParagraphSpacingOverride
        .removeListener(_onTypographyChanged);
    _summaryService.unregisterTranslationCallback(widget.bookId, _currentIndex);
    _translationScrollController?.dispose();
    _originalScrollController?.dispose();
    _paginator
      ?..removeListener(_onPaginatorChanged)
      ..dispose();
    _pdfReader?.dispose();
    _reader
      ..removeListener(_onReaderChanged)
      ..dispose();
    _tabController?.dispose();
    super.dispose();
  }

  /// 初始化章节内容
  ///
  /// 内容来源优先级：
  /// 1. 已传入的 openingContent（书籍第一页，用于「阅读」从开头开始）
  /// 2. 已传入的 chapterContent（预加载的内容）
  /// 3. 从文件路径重新加载（通过FormatRegistry解析）
  ///
  /// 同时检查内容长度，内容过短时自动切换到原文视图
  Future<void> _initializeContent() async {
    // PDF 原文按页面图像渲染，不依赖抽取文本；文本在缩写/译文 Tab 懒加载
    if (_isPdf) {
      _initializePdf();
      return;
    }

    // 恢复上次阅读位置：把一次性页码转成「打开意图」交给控制器消费
    final initialTarget = PagedOpenTarget.page(widget.initialPagedPage ?? 0);

    if (widget.openingContent != null && widget.openingContent!.isNotEmpty) {
      _content = widget.openingContent!;
      _title = widget.chapterTitle;
      _isVertical = widget.openingIsVertical;
      _plainText = widget.openingPlainText;
      _loadEmbeddedFonts(widget.openingFonts ?? const []);
      _paginator?.provideContent(
        -1,
        RenderedContent(
          _content,
          fonts: widget.openingFonts ?? const [],
          isVertical: widget.openingIsVertical,
          plainText: widget.openingPlainText,
        ),
      );
      _checkContentLength();
      _readerChapterIndex = -1;
      _reader.open(_content, target: initialTarget);
      _updateBookPaging();
      if (!mounted) return;
      setState(() => _isLoadingContent = false);
      return;
    }

    if (widget.chapterContent != null && widget.chapterContent!.isNotEmpty) {
      _content = widget.chapterContent!;
      _title = widget.chapterTitle;
      _paginator?.provideContent(_currentIndex, RenderedContent(_content));
      _checkContentLength();
      _readerChapterIndex = _currentIndex;
      _reader.open(_content, target: initialTarget);
      _updateBookPaging();
      if (!mounted) return;
      setState(() => _isLoadingContent = false);
      return;
    }

    if (widget.filePath != null) {
      if (!mounted) return;
      setState(() => _isLoadingContent = true);
      await _loadChapterContent(target: initialTarget);
      return;
    }

    if (!mounted) return;
    setState(() {
      _errorKind = _ReaderErrorKind.noContentOrPath;
      _isLoadingContent = false;
    });
  }

  /// 是否为 PDF 书籍
  bool get _isPdf => widget.book?.format == BookFormat.pdf;

  /// 是否为扫描版书籍（首次解析时按文本层判定并写入 metadata.json）
  bool get _isScanned => widget.book?.isScanned ?? false;

  /// 扫描版 PDF 是否可 OCR：AI 已配置且该配置保存的探测结论为支持看图
  bool get _canOcr => _isPdf && _isScanned && PdfOcrService().isAvailable;

  /// PDF 初始页（1 基全书页码）：优先续读页码，否则取当前章节起始页
  int _resolveInitialPdfPage() {
    if (widget.initialPage != null) return widget.initialPage!;
    final chapters =
        _allChapters.isNotEmpty ? _allChapters : (widget.chapters ?? const []);
    for (final chapter in chapters) {
      if (chapter.level == 0 && chapter.index == widget.chapterIndex) {
        return chapter.location.startPage ?? 1;
      }
    }
    return 1;
  }

  /// PDF 初始化：原文直接渲染页面，章节缺失时后台补解析
  void _initializePdf() {
    _title = widget.chapterTitle;
    _isLoadingContent = false;
    if (_allChapters.isEmpty) {
      unawaited(_loadPdfChapters());
    } else {
      _syncPdfChapter(_resolveInitialPdfPage());
    }
  }

  /// 后台解析 PDF 章节（目录/标题/页码范围），完成后按当前页同步
  Future<void> _loadPdfChapters() async {
    final chapters = await _fetchAllChapters();
    if (!mounted || chapters.isEmpty) return;
    setState(() {
      _allChapters = chapters;
      _chapters = chapters.where((c) => c.level == 0).toList();
    });
    if (widget.initialPage == null) {
      _pdfReader?.jumpToPage(_resolveInitialPdfPage());
    }
    _syncPdfChapter(_pdfReader?.currentPage ?? 1);
  }

  /// 按全书页码同步当前章节（标题/索引/缩写），跨章时清理上一章的文本缓存
  void _syncPdfChapter(int page) {
    if (_chapters.isEmpty) return;
    final index = _chapterIndexForPage(page);
    if (index < 0 || index == _currentIndex) return;
    _summaryService.unregisterTranslationCallback(widget.bookId, _currentIndex);
    setState(() {
      _currentIndex = index;
      _title = _chapters[index].title;
      _summaryChapter = null;
      _translationContent = null;
      _streamingTranslation = '';
      _isTranslating = false;
      _summaryGenerating = false;
      _errorKind = null;
      _errorDetail = null;
      _content = '';
      _contentTooShort = false;
    });
    _loadAbbreviation();
  }

  /// 全书页码 → 顶层章节索引（页码不在任何区间时取最近开始的章节）
  int _chapterIndexForPage(int page) => pdfChapterIndexForPage(_chapters, page);

  /// 解析完整章节列表（优先已传入的，其次从文件解析）
  Future<List<Chapter>> _fetchAllChapters() async {
    if (_allChapters.isNotEmpty) return _allChapters;
    final provided = widget.chapters;
    if (provided != null && provided.isNotEmpty) return provided;
    final filePath = widget.filePath;
    if (filePath == null) return [];
    final parser = FormatRegistry.getParser(_getFileExtension(filePath));
    return await parser?.getChapters(filePath) ?? [];
  }

  /// 确保当前章节的文本内容已提取（PDF 缩写/译文需要，原文不需要）
  ///
  /// 扫描版 PDF 若当前模型具备看图能力，改为逐页 OCR 得到文字（带进度提示）；
  /// 其余情况沿用解析器抽取文本层。
  Future<bool> _ensureTextContent() async {
    if (!_isPdf) return _content.isNotEmpty;
    if (_content.isNotEmpty) return true;
    if (_textContentLoading) return false;
    final filePath = widget.filePath;
    if (filePath == null) return false;

    _textContentLoading = true;
    try {
      final chapters = await _fetchAllChapters();
      if (chapters.isEmpty) return false;
      if (_chapters.isEmpty) {
        _chapters = chapters.where((c) => c.level == 0).toList();
      }
      final index = _chapterIndexForPage(_pdfReader?.currentPage ?? 1);
      if (index < 0 || index >= _chapters.length) return false;

      final chapter = _chapters[index];
      final String html;
      if (_canOcr) {
        final text = await _ocrChapterText(filePath, chapter);
        if (text.isEmpty) return false;
        html = text
            .split('\n')
            .where((line) => line.trim().isNotEmpty)
            .map((line) => '<p>${line.trim()}</p>')
            .join('\n');
      } else {
        final parser = FormatRegistry.getParser(_getFileExtension(filePath));
        if (parser == null) return false;
        final rendered = await parser.getChapterContentMerged(
          filePath,
          chapter,
          chapters,
        );
        if (rendered == null || rendered.html.isEmpty) return false;
        html = rendered.html;
      }

      if (!mounted) return true;
      setState(() {
        _allChapters = chapters;
        _currentIndex = index;
        _title = chapter.title;
        _content = html;
      });
      _checkContentLength();
      return true;
    } catch (e, stackTrace) {
      _log.e('ChapterScreen', '提取 PDF 章节文本失败', e, stackTrace);
      return false;
    } finally {
      _textContentLoading = false;
    }
  }

  /// 扫描版章节 OCR：优先识别当前章节页，再识别整本其余页面（结果按页缓存）
  ///
  /// 返回当前章节页码范围内已识别出的文字；识别过程通过进度状态提示用户。
  Future<String> _ocrChapterText(String filePath, Chapter chapter) async {
    if (!mounted) return '';
    final ocr = PdfOcrService();
    final startPage = chapter.location.startPage ?? 1;
    final endPage = chapter.location.endPage ?? startPage;
    final token = ++_ocrToken;

    setState(() {
      _ocrRunning = true;
      _ocrDone = 0;
      _ocrTotal = 0;
    });

    try {
      await ocr.ensureBookOcr(
        bookId: widget.bookId,
        filePath: filePath,
        priorityStart: startPage,
        priorityEnd: endPage,
        isCancelled: () => !mounted || token != _ocrToken,
        onProgress: (progress) {
          if (!mounted || token != _ocrToken) return;
          setState(() {
            _ocrDone = progress.done;
            _ocrTotal = progress.total;
          });
        },
      );
    } finally {
      if (mounted && token == _ocrToken) {
        setState(() => _ocrRunning = false);
      }
    }

    return ocr.chapterText(widget.bookId, startPage, endPage);
  }

  /// 打开译文 Tab：先补齐文本，再触发生成
  Future<void> _ensureTextContentThenTranslate() async {
    await _ensureTextContent();
    if (!mounted) return;
    await _ensureTranslation();
  }

  /// 打开缩写 Tab（扫描版 OCR 场景）：先补齐 OCR 文本，再生成并缓存缩写
  ///
  /// 普通书籍仍保持「缩写仅读缓存」的既有行为；只有扫描版 PDF 在模型具备
  /// 看图能力时，才用 OCR 出的文字主动生成一次缩写。
  Future<void> _ensureTextContentThenAbbreviate() async {
    if (!_canOcr) return;
    if (_summaryChapter?.abbreviation != null) return;
    if (_summaryGenerating) return;

    final ready = await _ensureTextContent();
    if (!ready || !mounted) return;
    if (_contentTooShort) return;

    setState(() => _summaryGenerating = true);
    try {
      final buffer = StringBuffer();
      await for (final chunk in _aiService.generateChapterAbbreviationStream(
        _summaryService.stripHtml(_content),
        language: _summaryLang,
      )) {
        buffer.write(chunk);
      }
      final cleaned = _summaryService.removeThinkingProcess(buffer.toString());
      if (!mounted) return;
      if (cleaned.isEmpty) return;

      final chapter = Chapter(
        bookId: widget.bookId,
        index: _currentIndex,
        title: _title,
        location: ChapterLocation(),
        abbreviation: cleaned,
      );
      await _summaryService.saveChapterAbbreviation(
        chapter,
        language: _summaryLang,
      );
      if (!mounted) return;
      setState(() => _summaryChapter = chapter);
    } catch (e, stackTrace) {
      _log.e('ChapterScreen', '生成扫描版缩写失败', e, stackTrace);
    } finally {
      if (mounted) setState(() => _summaryGenerating = false);
    }
  }

  /// PDF 页码变化：同步章节标题并按页节流保存阅读位置
  void _onPdfPageChanged(int page) {
    _syncPdfChapter(page);
    _scheduleSaveReadingPosition();
  }

  /// 检查内容长度
  ///
  /// 内容不超过一页（约 2000 字节）时标记为过短，置灰缩写 Tab。
  /// 内容每次变化后顺带尝试按正文检测语言（仅在书籍未记录语言时）。
  void _checkContentLength() {
    final textContent = _summaryService.stripHtml(_content);
    _contentTooShort = !_summaryService.shouldAbbreviate(textContent);
    unawaited(_hideTranslationTabIfSameLanguageByContent());
  }

  /// 书籍未记录语言时按正文检测源语言
  ///
  /// 检测结果与程序语言选项一致时，原文即目标语言、无需翻译，
  /// 将译文Tab整体去掉（而不是仅置灰）。每本书只检测一次，
  /// 检测结果会由 AIService 回写到 Book.language，后续打开不再重复检测。
  Future<void> _hideTranslationTabIfSameLanguageByContent() async {
    if (_contentLanguageChecked) return;
    // AI 未配置或译文Tab已隐藏时无需检测
    if (!_showTranslationTab) return;
    final bookLanguage = widget.book?.language?.trim();
    if (bookLanguage != null && bookLanguage.isNotEmpty) return;
    if (_content.isEmpty) return;
    _contentLanguageChecked = true;

    final targetLang = _aiService
        .resolveOutputLanguage(_settingsService.settings.languageSettings);
    final sourceLang = await _aiService.detectSourceLanguage(
      content: _content,
      bookId: widget.book?.id,
    );
    if (!mounted) return;

    setState(() {
      _sourceLang = sourceLang;
      _targetLang = targetLang;
      _translationTabDisabled = sourceLang == targetLang;
    });
    if (sourceLang == targetLang) {
      _setTranslationTabVisible(false);
    }
  }

  /// 运行时注册 EPUB 内嵌字体（通过 FontLoader）
  ///
  /// 字体家族已注册过则跳过，避免重复加载同一字体。
  void _loadEmbeddedFonts(List<EmbeddedFont> fonts) {
    for (final font in fonts) {
      final family = font.family.trim();
      if (family.isEmpty || _loadedFontFamilies.contains(family)) continue;
      _loadedFontFamilies.add(family);

      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.view(font.bytes.buffer)));
      loader.load();
    }
  }

  /// 书籍语言属性与当前程序语言选项一致时不显示译文Tab
  ///
  /// 优先依据书籍元数据（OPF dc:language）判断，语言代码先标准化
  /// （如 'zh-CN' / 'zho' → 'zh'）；书籍未记录语言时先保持显示，
  /// 内容加载后由 `_hideTranslationTabIfSameLanguageByContent()` 按正文检测再决定。
  bool _shouldShowTranslationTab() {
    final bookLanguage = widget.book?.language?.trim();
    if (bookLanguage == null || bookLanguage.isEmpty) return true;
    final targetLang = _aiService
        .resolveOutputLanguage(_settingsService.settings.languageSettings);
    final sourceLang = _aiService.convertLanguageCodeToStandard(bookLanguage);
    return sourceLang != targetLang;
  }

  /// 初始化语言设置
  ///
  /// 确定源语言和目标语言，判断译文Tab是否禁用
  Future<void> _initializeLanguageSettings() async {
    final langSettings = SettingsService().settings.languageSettings;

    _sourceLang = await _aiService.detectSourceLanguage(bookLanguage: widget.book?.language, content: _content, bookId: widget.book?.id);

    _targetLang = _aiService.resolveOutputLanguage(langSettings);

    _summaryLang = _targetLang ?? 'zh';
    _translationTabDisabled = _sourceLang == _targetLang;

    _log.d('ChapterScreen', '源语言=$_sourceLang, 目标语言=$_targetLang, 摘要语言=$_summaryLang, 译文Tab禁用=$_translationTabDisabled');

    _loadAbbreviation();
  }

  /// 读取已缓存的章节缩写并显示（仅读缓存，不生成、不调用AI）
  Future<void> _loadAbbreviation() async {
    if (!_showSummaryTab) return;
    final abbreviation = await _summaryService.getChapterAbbreviation(
      widget.bookId, _currentIndex,
      language: _summaryLang,
    );
    if (!mounted) return;
    setState(() => _summaryChapter = abbreviation);
  }

  /// 从文件加载章节内容
  ///
  /// 使用FormatRegistry获取对应格式的解析器，
  /// 解析章节列表并获取指定章节的内容
  Future<void> _loadChapterContent({
    PagedOpenTarget target = PagedOpenTarget.first,
  }) async {
    try {
      // 合并章节内容需要完整章节列表（含子章节），否则顶层章节的正文会丢失
      List<Chapter> chapters =
          _allChapters.isNotEmpty ? _allChapters : (widget.chapters ?? []);

      if (chapters.isEmpty && widget.filePath != null) {
        final extension = _getFileExtension(widget.filePath!);
        final parser = FormatRegistry.getParser(extension);

        if (parser != null) {
          chapters = await parser.getChapters(widget.filePath!);
        } else {
          _log.e('ChapterScreen', '不支持的格式: $extension');
        }
      }

      _allChapters = chapters;
      final topLevelChapters = chapters.where((c) => c.level == 0).toList();
      _chapters = topLevelChapters;
      // 章节列表延迟加载时同步给后台分页器
      _paginator?.syncCounts(
        chapterCount: topLevelChapters.length,
        hasOpening: widget.filePath != null ||
            (widget.openingContent != null && widget.openingContent!.isNotEmpty),
      );

      if (_currentIndex < 0 ||
          _currentIndex >= topLevelChapters.length) {
        if (!mounted) return;
        setState(() {
          _errorKind = _ReaderErrorKind.indexOutOfRange;
          _errorDetail = '$_currentIndex/${topLevelChapters.length}';
          _isLoadingContent = false;
        });
        return;
      }

      final chapter = topLevelChapters[_currentIndex];
      _title = chapter.title;

      RenderedContent? rendered;
      try {
        if (widget.filePath != null) {
          final extension = _getFileExtension(widget.filePath!);
          final parser = FormatRegistry.getParser(extension);

          if (parser != null) {
            rendered = await parser.getChapterContentMerged(
              widget.filePath!,
              chapter,
              chapters,
            );
          }
        }
      } catch (e) {
        _log.e('ChapterScreen', '获取章节内容失败', e);
      }

      if (rendered == null || rendered.html.isEmpty) {
        if (!mounted) return;
        setState(() {
          _errorKind = _ReaderErrorKind.emptyContent;
          _isLoadingContent = false;
        });
        return;
      }

      _loadEmbeddedFonts(rendered.fonts);
      _paginator?.provideContent(_currentIndex, rendered);

      final content = rendered.html;
      final isVertical = rendered.isVertical;
      final renderedPlainText = rendered.plainText;
      if (!mounted) return;
      setState(() {
        _content = content;
        _isVertical = isVertical;
        _plainText = renderedPlainText;
        _isLoadingContent = false;
      });
      _checkContentLength();
      // 内容就绪后把「打开到某位置」的意图交给分页控制器，由其分页稳定后定位
      _readerChapterIndex = _currentIndex;
      _reader.open(content, target: target);
      _updateBookPaging();
      // 新内容渲染后重置滚动到顶部（翻章后新章节从顶部开始阅读）
      _resetScrollAfterChapterChange();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorKind = _ReaderErrorKind.loadFailed;
        _errorDetail = '$e';
        _isLoadingContent = false;
      });
    }
  }

  /// 获取文件扩展名（包含点，如 .epub）
  String _getFileExtension(String filePath) {
    final lastDot = filePath.lastIndexOf('.');
    if (lastDot == -1) return '';
    return filePath.substring(lastDot).toLowerCase();
  }

  /// 翻章后把滚动条复位到顶部
  void _resetScrollAfterChapterChange() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_originalScrollController?.hasClients == true) {
        _originalScrollController!.jumpTo(0);
      }
      if (_translationScrollController?.hasClients == true) {
        _translationScrollController!.jumpTo(0);
      }
      _currentScrollAnchor = const ScrollAnchor();
    });
  }

  /// 后台分页内容加载器：index = -1 为书籍开头页
  Future<RenderedContent?> _loadChapterRendered(int index) async {
    final filePath = widget.filePath;
    if (index < 0) {
      if (widget.openingContent != null && widget.openingContent!.isNotEmpty) {
        return RenderedContent(
          widget.openingContent!,
          fonts: widget.openingFonts ?? const [],
          isVertical: widget.openingIsVertical,
          plainText: widget.openingPlainText,
        );
      }
      if (filePath == null) return null;
      final parser = FormatRegistry.getParser(_getFileExtension(filePath));
      return parser?.getOpeningContent(filePath);
    }

    if (filePath == null || index >= _chapters.length) return null;
    final parser = FormatRegistry.getParser(_getFileExtension(filePath));
    if (parser == null) return null;
    final chapters =
        _allChapters.isNotEmpty ? _allChapters : (widget.chapters ?? []);
    return parser.getChapterContentMerged(filePath, _chapters[index], chapters);
  }

  /// 分页阅读控制器上报可用尺寸：驱动全书后台分页按同一几何尺寸重排
  void _onReaderLayout(double width, double height) {
    final paginator = _paginator;
    if (paginator == null) return;
    final visible = _showingOpening ? -1 : _currentIndex;
    paginator.setPriority(visible);
    paginator.configure(
      width,
      height,
      // 当前章正由控制器测量，后台先跳过它，测完经 adopt 回填，避免重复测最大的一章
      exclude: _reader.usesExternalPages ? null : visible,
    );
  }

  /// 后台分页进度变化：刷新全书页码；界面重排后替换可视章节页列表
  void _onPaginatorChanged() {
    if (!mounted) return;
    final paginator = _paginator;
    if (paginator == null) return;

    final index = _showingOpening ? -1 : _currentIndex;
    if (_reader.usesExternalPages) {
      final revision = paginator.revisionFor(index);
      if (revision != 0 && revision != _appliedPagesRevision) {
        final result = paginator.pagesFor(index);
        if (result != null && result.pages.isNotEmpty) {
          _appliedPagesRevision = revision;
          _reader.replacePages(
            result.pages,
            pageStartBlocks: result.pageStartBlocks,
            blockTexts: result.blockTexts,
          );
        }
      }
    }
    _updateBookPaging();
  }

  /// 把后台分页进度同步到页码指示（前缀未知时回退章节内页码）
  void _updateBookPaging() {
    final paginator = _paginator;
    if (paginator == null) return;
    final index = _showingOpening ? -1 : _currentIndex;
    _reader.updateBookPaging(
      pageStart: paginator.startPageFor(index),
      totalPages: paginator.totalPages,
    );
  }

  /// 控制器测完可视章节后，把结果回填给后台分页器（避免重复测量、页码统一）
  void _adoptVisibleChapter() {
    final paginator = _paginator;
    if (paginator == null) return;
    if (_reader.usesExternalPages || _reader.isMeasuring) return;
    if (_reader.pages.isEmpty) return;
    final index = _showingOpening ? -1 : _currentIndex;
    if (_readerChapterIndex != index) return;
    paginator.adopt(
      index,
      PaginatedBlocks(
        pages: _reader.pages,
        pageStartBlocks: _reader.pageStartBlocks,
        blockTexts: _reader.blockTexts,
      ),
      html: _content,
    );
  }

  /// 捕获指定Tab的滚动锚点到共享变量
  void _captureScrollAnchor(int tabIndex) {
    ScrollController? controller;

    if (tabIndex == 0) {
      controller = _originalScrollController;
    } else if (_showTranslationTab && tabIndex == _translationTabIndex) {
      controller = _translationScrollController;
    } else {
      return;
    }

    if (controller == null || !controller.hasClients) {
      return;
    }

    final maxScroll = controller.position.maxScrollExtent;
    if (maxScroll > 0) {
      _currentScrollAnchor = ScrollAnchor(
        scrollRatio: controller.offset / maxScroll,
      );
    }
  }

  /// 将共享的滚动锚点恢复到指定Tab
  void _syncScrollToTab(int tabIndex) {
    ScrollController? controller;

    if (tabIndex == 0) {
      controller = _originalScrollController;
    } else if (_showTranslationTab && tabIndex == _translationTabIndex) {
      controller = _translationScrollController;
    } else {
      return;
    }

    if (controller == null || !controller.hasClients) {
      return;
    }

    final maxScroll = controller.position.maxScrollExtent;
    final targetOffset = _currentScrollAnchor.scrollRatio * maxScroll;
    controller.jumpTo(targetOffset.clamp(0.0, maxScroll));
  }

  /// 清理 <code> 和 <pre> 标签中多余的反斜杠
  String _cleanCodeBackslashes(String html) {
    return html.replaceAllMapped(
      RegExp(r'(<code[^>]*>)([\s\S]*?)(</code>)|(<pre[^>]*>)([\s\S]*?)(</pre>)',
          caseSensitive: false),
      (match) {
        if (match.group(0)!.startsWith('<code') ||
            match.group(0)!.startsWith('<CODE')) {
          final content = match.group(2)!;
          return '${match.group(1)}${content.replaceAll(r'\\', r'\')}${match.group(3)}';
        } else {
          final content = match.group(5)!;
          return '${match.group(4)}${content.replaceAll(r'\\', r'\')}${match.group(6)}';
        }
      },
    );
  }

  /// 将HTML中的代码块替换为唯一占位符
  ///
  /// 返回处理后的HTML与原始代码块列表。
  (String, List<String>) _extractCodeBlocksToPlaceholders(String html) {
    final codeBlocks = <String>[];
    final codeRegex = RegExp(
        r'(<code[^>]*>[\s\S]*?</code>)|(<pre[^>]*>[\s\S]*?</pre>)',
        caseSensitive: false,
        dotAll: true);

    int index = 0;
    final result = html.replaceAllMapped(codeRegex, (match) {
      codeBlocks.add(match.group(0)!);
      return '%%ZHIDU_CODE_BLOCK_${index++}%%';
    });

    return (result, codeBlocks);
  }

  /// 将占位符替换回原始代码块
  String _restorePlaceholdersToCodeBlocks(
      String html, List<String> codeBlocks) {
    final placeholderRegex = RegExp(r'%%ZHIDU_CODE_BLOCK_(\d+)%%');
    return html.replaceAllMapped(placeholderRegex, (match) {
      final index = int.tryParse(match.group(1)!) ?? -1;
      if (index >= 0 && index < codeBlocks.length) {
        return codeBlocks[index];
      }
      return match.group(0)!;
    });
  }

  /// 确保章节译文存在（加载缓存或触发流式生成）
  Future<void> _ensureTranslation() async {
    if (_translationTabDisabled) return;
    if (_targetLang == null || _content.isEmpty) return;

    if (!_aiService.isConfigured) return;

    try {
      setState(() {
        _isTranslating = true;
        _streamingTranslation = '';
      });

      final (contentWithPlaceholders, codeBlocks) =
          _extractCodeBlocksToPlaceholders(_content);

      _summaryService.registerTranslationCallback(widget.bookId, _currentIndex, (content) {
        if (mounted) {
          _captureScrollAnchor(2);
          setState(() { _streamingTranslation = _restorePlaceholdersToCodeBlocks(content, codeBlocks); });
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _syncScrollToTab(2);
          });
        }
      });

      final translation = await _summaryService.ensureChapterTranslation(
        bookId: widget.bookId,
        chapterIndex: _currentIndex,
        content: contentWithPlaceholders,
        chapterTitle: _title,
        sourceLang: _sourceLang ?? 'zh',
        targetLang: _targetLang!,
      );

      if (!mounted) return;
      setState(() {
        _translationContent = translation != null
            ? _restorePlaceholdersToCodeBlocks(_cleanCodeBackslashes(translation), codeBlocks)
            : null;
        _isTranslating = false;
        _streamingTranslation = '';
      });
    } catch (e, stackTrace) {
      _log.e('ChapterScreen', '翻译失败', e, stackTrace);
      if (mounted) {
        setState(() {
          _isTranslating = false;
          _streamingTranslation = '';
        });
      }
    }
  }

  /// 排版设置变化（字号/行距/段距）：更新样式并就地重新分页
  void _onTypographyChanged() {
    if (!mounted) return;
    final font = _effectiveFontSize(
        _settingsService.readerFontSizeOverride.value);
    final line = _effectiveLineHeight(
        _settingsService.readerLineHeightOverride.value);
    final spacing = _effectiveParagraphSpacing(
        _settingsService.readerParagraphSpacingOverride.value);
    if (font == _readerFontSize &&
        line == _readerLineHeight &&
        spacing == _paragraphSpacing) {
      return;
    }

    _readerFontSize = font;
    _readerLineHeight = line;
    _paragraphSpacing = spacing;
    _contentTextStyle = TextStyle(fontSize: font, height: line);

    _reader.updateTypography(_contentTextStyle, spacing);
    _paginator?.updateTypography(_contentTextStyle, spacing);

    // 分页视图：保留当前页重新分页（不播放跨章过渡）；竖排只需重建
    // PDF 原文是固定版式，排版设置只作用于缩写/译文文本
    if (!_isPdf && !_isVertical && _content.isNotEmpty) {
      _reader.open(
        _content,
        target: PagedOpenTarget.page(_reader.currentPage),
        animate: false,
      );
    }
    setState(() {});
  }

  /// 生效值 = 全局覆盖值 → 原书排版 → 应用默认值
  double _effectiveFontSize(double? override) =>
      override ?? widget.bookTypography?.fontSize ?? _defaultFontSize;

  double _effectiveLineHeight(double? override) =>
      override ?? widget.bookTypography?.lineHeight ?? _defaultLineHeight;

  double _effectiveParagraphSpacing(double? override) =>
      override ??
      widget.bookTypography?.paragraphSpacing ??
      _defaultParagraphSpacing;

  /// 调整字号（步长 2，范围 12~40）
  void _adjustFontSize(double delta) {
    final value = (_readerFontSize + delta).clamp(12.0, 40.0);
    _settingsService.setReaderFontSize(value);
  }

  /// 调整行距（步长 0.1，范围 1.1~2.4）
  void _adjustLineHeight(double delta) {
    final value =
        (((_readerLineHeight + delta) * 10).round() / 10).clamp(1.1, 2.4);
    _settingsService.setReaderLineHeight(value);
  }

  /// 调整段距（步长 0.2，范围 0~2.0，系数相对字号）
  void _adjustParagraphSpacing(double delta) {
    final value =
        (((_paragraphSpacing + delta) * 10).round() / 10).clamp(0.0, 2.0);
    _settingsService.setReaderParagraphSpacing(value);
  }

  /// 排版设置菜单（文字 / 行距 / 段距 三组，各含 +、-、重置）
  Widget _buildTypographyMenu() {
    final loc = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildTypographyRow(
            loc.readerTypographyFontSize,
            Icons.text_fields,
            onIncrease: () => _adjustFontSize(2),
            onDecrease: () => _adjustFontSize(-2),
            // 清除全局覆盖，回到当前书籍原书排版（未定义则应用默认值）
            onReset: () => _settingsService.setReaderFontSize(null),
          ),
          const Divider(height: 10),
          _buildTypographyRow(
            loc.readerTypographyLineHeight,
            Icons.format_line_spacing,
            onIncrease: () => _adjustLineHeight(0.1),
            onDecrease: () => _adjustLineHeight(-0.1),
            onReset: () => _settingsService.setReaderLineHeight(null),
          ),
          const Divider(height: 10),
          _buildTypographyRow(
            loc.readerTypographyParagraphSpacing,
            Icons.space_bar,
            onIncrease: () => _adjustParagraphSpacing(0.2),
            onDecrease: () => _adjustParagraphSpacing(-0.2),
            onReset: () =>
                _settingsService.setReaderParagraphSpacing(null),
          ),
        ],
      ),
    );
  }

  /// PDF 页面适配菜单（整页适配 / 宽度适配）
  Widget _buildPdfFitMenu() {
    final loc = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildPdfFitItem(
            PdfPageFitMode.contain,
            loc.readerPdfFitContain,
            Icons.fit_screen,
          ),
          _buildPdfFitItem(
            PdfPageFitMode.width,
            loc.readerPdfFitWidth,
            Icons.swap_horiz,
          ),
        ],
      ),
    );
  }

  /// 单个页面适配选项（选中项右侧显示对勾）
  Widget _buildPdfFitItem(PdfPageFitMode mode, String label, IconData icon) {
    final selected = _pdfFitMode == mode;
    return MenuItemButton(
      leadingIcon: Icon(icon, size: 18),
      trailingIcon: selected ? const Icon(Icons.check, size: 18) : null,
      onPressed: selected
          ? null
          : () {
              setState(() => _pdfFitMode = mode);
              _settingsService.setPdfPageFitMode(mode);
            },
      child: Text(label),
    );
  }

  /// 一组排版操作：标签 + 字体/行距/段距图标 + 加/减/重置
  Widget _buildTypographyRow(
    String label,
    IconData icon, {
    required VoidCallback onIncrease,
    required VoidCallback onDecrease,
    required VoidCallback onReset,
  }) {
    final loc = AppLocalizations.of(context)!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(width: 6),
        SizedBox(
          width: 34,
          child: Text(label, style: Theme.of(context).textTheme.bodySmall),
        ),
        IconButton(
          icon: const Icon(Icons.add),
          iconSize: 18,
          visualDensity: VisualDensity.compact,
          tooltip: '$label +',
          onPressed: onIncrease,
        ),
        IconButton(
          icon: const Icon(Icons.remove),
          iconSize: 18,
          visualDensity: VisualDensity.compact,
          tooltip: '$label -',
          onPressed: onDecrease,
        ),
        IconButton(
          icon: const Icon(Icons.settings_backup_restore),
          iconSize: 18,
          visualDensity: VisualDensity.compact,
          tooltip: loc.readerTypographyResetTooltip(label),
          onPressed: onReset,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _title,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w500,
                // 显式取 AppBar 前景色：textTheme 自带 onSurface 颜色，浅色模式下
                // 会让主色背景上的标题变黑、难以辨认
                color: Theme.of(context).appBarTheme.foregroundColor,
              ),
          overflow: TextOverflow.ellipsis,
        ),
        centerTitle: true,
        elevation: 0,
        actions: [
          // PDF 原文页：页面适配（整页 / 宽度）；其余情况：文本排版设置
          if (_isPdf && (_tabController?.index ?? 0) == 0)
            MenuAnchor(
              builder: (context, controller, child) => IconButton(
                icon: const Icon(Icons.format_size),
                tooltip: loc.readerPdfPageFit,
                onPressed: () =>
                    controller.isOpen ? controller.close() : controller.open(),
              ),
              menuChildren: [_buildPdfFitMenu()],
            )
          else
            MenuAnchor(
              builder: (context, controller, child) => IconButton(
                icon: const Icon(Icons.format_size),
                tooltip: loc.readerTypographySettings,
                onPressed: () =>
                    controller.isOpen ? controller.close() : controller.open(),
              ),
              menuChildren: [_buildTypographyMenu()],
            ),
        ],
      ),
      body: Stack(
        children: [
          _buildBody(),
          // 全书后台分页的离屏测量列（不参与显示与点击）
          if (_paginator != null)
            Positioned(
              left: -100000,
              top: 0,
              child: IgnorePointer(
                child: BookPaginatorHost(paginator: _paginator!),
              ),
            ),
        ],
      ),
    );
  }

  /// 构建主体内容
  ///
  /// 根据状态显示不同视图：
  /// 1. 加载中 -> 加载视图
  /// 2. 有错误且无内容 -> 错误视图
  /// 3. 其他 -> 带Tab布局的原文/缩写/译文视图
  Widget _buildBody() {
    if (_isLoadingContent) {
      return _buildLoadingView();
    }

    if (_errorKind != null && _content.isEmpty) {
      return _buildErrorView();
    }

    // 始终使用Tab布局，无摘要/有缓存摘要状态在缩写 Tab 内部处理
    return _buildSummaryView();
  }

  /// 构建加载视图
  Widget _buildLoadingView() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            AppLocalizations.of(context)!.readerLoadingChapter,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
        ],
      ),
    );
  }

  /// 构建错误视图
  Widget _buildErrorView() {
    final loc = AppLocalizations.of(context)!;
    final message = switch (_errorKind) {
      _ReaderErrorKind.noContentOrPath => loc.readerErrorNoContentOrPath,
      _ReaderErrorKind.emptyContent => loc.readerErrorEmptyContent,
      _ReaderErrorKind.indexOutOfRange =>
        loc.readerErrorIndexOutOfRange(_errorDetail ?? ''),
      _ReaderErrorKind.loadFailed =>
        loc.readerErrorLoadFailed(_errorDetail ?? ''),
      null => '',
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline,
              size: 64,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(
              loc.readerErrorTitle,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  /// 构建章节阅读主视图（垂直Tab布局）
  ///
  /// 布局说明：
  /// - 左侧：垂直Tab栏（原文/缩写/译文切换）
  /// - 右侧：TabBarView内容区
  ///
  /// PDF 原文由 PdfReadingView 渲染页面图像，翻页手势与 EPUB 一致。
  Widget _buildSummaryView() {
    final bool abbreviationDisabled = _contentTooShort;

    final selectedColor = Theme.of(context).colorScheme.primary.withAlpha(40);
    final unselectedColor =
        Theme.of(context).colorScheme.onSurfaceVariant.withAlpha(40);

    return Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              _buildVerticalTab(0, Icons.menu_book,
                  selectedColor: selectedColor,
                  unselectedColor: unselectedColor),
              Container(
                  height: 1,
                  width: 44,
                  color: Theme.of(context).colorScheme.outlineVariant),
              if (_showSummaryTab) ...[
                _buildVerticalTab(_summaryTabIndex, Icons.auto_awesome,
                    selectedColor: selectedColor,
                    unselectedColor: unselectedColor,
                    disabled: abbreviationDisabled),
                Container(
                    height: 1,
                    width: 44,
                    color: Theme.of(context).colorScheme.outlineVariant),
              ],
              if (_showTranslationTab) ...[
                _buildVerticalTab(_translationTabIndex, Icons.translate,
                    selectedColor: selectedColor,
                    unselectedColor: unselectedColor,
                    disabled: _translationTabDisabled),
                Container(
                    height: 1,
                    width: 44,
                    color: Theme.of(context).colorScheme.outlineVariant),
              ],
              _buildVerticalTab(_directoryTabIndex, Icons.toc,
                  selectedColor: selectedColor,
                  unselectedColor: unselectedColor),
            ],
          ),
          Expanded(
            child: Container(
              color: selectedColor,
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildOriginalTextView(),
                  if (_showSummaryTab) _buildSummaryContent(),
                  if (_showTranslationTab) _buildTranslationView(),
                  _buildDirectoryView(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 构建目录视图：封面 + 全书章节列表（复用书籍详情页的封面与列表样式）
  Widget _buildDirectoryView() {
    final chapters = _allChapters.isNotEmpty ? _allChapters : _chapters;
    return ChapterDirectory(
      book: widget.book,
      chapters: chapters,
      currentChapterIndex: _currentIndex,
      onChapterTap: _jumpFromDirectory,
    );
  }

  /// 目录点击：跳到目标章节（子章节定位到其标题所在页），并切回原文 Tab
  void _jumpFromDirectory(Chapter chapter) {
    _gotoChapterNode(chapter);
    _tabController?.animateTo(0);
  }

  /// 跳转到章节节点：顶层章节跳首页，子章节跳到其标题所在页
  ///
  /// 目录点击与正文内链接点击共用此逻辑。
  void _gotoChapterNode(Chapter chapter) {
    if (_isPdf) {
      _jumpToPdfChapter(chapter);
      return;
    }

    final top = _topLevelChapterOf(chapter);
    final index = _chapters.indexWhere((c) => c.index == top.index);
    if (index < 0) return;

    final anchor = chapter.level > 0 ? chapter.title : null;
    if (!_showingOpening && index == _currentIndex) {
      // 同一章内定位：无需重新加载内容，控制器直接按锚点重新定位
      _reader.retarget(
        anchor == null ? PagedOpenTarget.first : PagedOpenTarget.atAnchor(anchor),
      );
    } else {
      _navigateToChapter(index, anchor: anchor);
    }
  }

  /// PDF 目录跳转：按目标章节起始页跳转（子章节按自身起始页定位）
  void _jumpToPdfChapter(Chapter chapter) {
    final top = _topLevelChapterOf(chapter);
    final index = _chapters.indexWhere((c) => c.index == top.index);
    if (index < 0) return;

    final page = chapter.location.startPage ??
        top.location.startPage ??
        1;
    _pdfReader?.jumpToPage(page);
    if (index != _currentIndex) {
      // 跳转后的 onPageChanged 也会同步，这里先更新避免目录高亮/标题滞后
      _summaryService.unregisterTranslationCallback(widget.bookId, _currentIndex);
      setState(() {
        _currentIndex = index;
        _title = top.title;
        _summaryChapter = null;
        _translationContent = null;
        _streamingTranslation = '';
        _isTranslating = false;
        _errorKind = null;
        _errorDetail = null;
        _content = '';
        _contentTooShort = false;
      });
      _loadAbbreviation();
    }
  }

  /// 阅读正文中点击链接：解析 href 并跳到对应章节/锚点位置
  ///
  /// 支持相对路径（如 `text00001.html`、`text00005.html#bw1`）与同文件锚点
  /// （`#anchor`）：锚点若命中某个子章节，定位到该子章节标题所在页；否则按锚点
  /// id 在目标章节中取文本，定位到该文本所在页（如章节标题链接回目录的对应条目）。
  /// 指向图片的目录项已在解析阶段作为独立章节，普通匹配即可跳转。
  void _onLinkTap(String href) {
    final lower = href.toLowerCase();
    const externalPrefixes = [
      'http://', 'https://', 'mailto:', 'tel:', 'javascript:',
    ];
    if (lower.isEmpty || externalPrefixes.any(lower.startsWith)) return;

    final resolved = _resolveHref(_currentChapterFile(), href);
    if (resolved == null) return;
    final targetFile = resolved.$1.toLowerCase();
    final targetAnchor = resolved.$2;

    final list = _allChapters.isNotEmpty ? _allChapters : _chapters;
    Chapter? fileMatch;
    Chapter? anchorMatch;
    for (final c in list) {
      final parts = _splitHref(c.location.href);
      if (parts == null) continue;
      if (parts.$1.toLowerCase() != targetFile) continue;

      fileMatch ??= c;
      if (targetAnchor.isNotEmpty &&
          parts.$2.toLowerCase() == targetAnchor.toLowerCase()) {
        anchorMatch = c;
        break;
      }
    }

    if (anchorMatch != null) {
      _gotoChapterNode(anchorMatch);
      return;
    }
    if (fileMatch == null) return;
    if (targetAnchor.isEmpty) {
      _gotoChapterNode(fileMatch);
      return;
    }
    unawaited(_gotoChapterAnchor(fileMatch, targetAnchor));
  }

  /// 跳到「文件内锚点」位置：按锚点 id 从源文件取文本，再按文本定位到所在页
  Future<void> _gotoChapterAnchor(Chapter chapter, String anchorId) async {
    final top = _topLevelChapterOf(chapter);
    final index = _chapters.indexWhere((c) => c.index == top.index);
    if (index < 0) return;

    String? anchorText;
    final filePath = widget.filePath;
    final chapterHref = chapter.location.href;
    if (filePath != null && chapterHref != null) {
      final parser = FormatRegistry.getParser(_getFileExtension(filePath));
      anchorText =
          await parser?.getAnchorText(filePath, chapterHref, anchorId);
    }
    if (!mounted) return;

    final text = (anchorText != null && anchorText.trim().isNotEmpty)
        ? anchorText.trim()
        : null;
    if (!_showingOpening && index == _currentIndex) {
      _reader.retarget(
        text == null ? PagedOpenTarget.first : PagedOpenTarget.atAnchor(text),
      );
    } else {
      _navigateToChapter(index, anchor: text);
    }
  }

  /// 当前正文所对应的文件（用于解析相对 href）
  ///
  /// 开头页由多个前置文件合并，无法精确回溯来源，按首个章节所在目录近似解析。
  String? _currentChapterFile() {
    if (_showingOpening) {
      final first = _allChapters.isNotEmpty ? _allChapters.first : null;
      return _splitHref(first?.location.href)?.$1;
    }
    if (_currentIndex >= 0 && _currentIndex < _chapters.length) {
      return _splitHref(_chapters[_currentIndex].location.href)?.$1;
    }
    return null;
  }

  /// 拆分 href 为「文件路径 + 锚点」（均未规范化）
  (String, String)? _splitHref(String? href) {
    if (href == null || href.isEmpty) return null;
    final hash = href.indexOf('#');
    if (hash < 0) return (href, '');
    return (href.substring(0, hash), href.substring(hash + 1));
  }

  /// 将 [href] 相对 [currentFile] 解析为「规范化文件路径 + 锚点」
  (String, String)? _resolveHref(String? currentFile, String href) {
    final parts = _splitHref(href);
    if (parts == null) return null;
    final targetFile = parts.$1;
    final anchor = parts.$2;

    final String resolvedFile;
    if (targetFile.isEmpty) {
      resolvedFile = _normalizePath(currentFile ?? '');
    } else if (targetFile.startsWith('/')) {
      resolvedFile = _normalizePath(targetFile.substring(1));
    } else {
      final base = _dirname(currentFile ?? '');
      resolvedFile = _normalizePath(base.isEmpty ? targetFile : '$base/$targetFile');
    }
    return (resolvedFile, anchor);
  }

  /// 取路径所在目录（不含末尾文件名）
  String _dirname(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? '' : path.substring(0, i);
  }

  /// 规范化路径：统一分隔符并折叠 `.` / `..` 段
  String _normalizePath(String path) {
    final segments = <String>[];
    for (final seg in path.replaceAll('\\', '/').split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (segments.isNotEmpty) segments.removeLast();
        continue;
      }
      segments.add(seg);
    }
    return segments.join('/');
  }

  /// 找到章节所属的顶层章节（level==0）
  Chapter _topLevelChapterOf(Chapter chapter) {
    if (chapter.level == 0) return chapter;
    final index = _allChapters.indexWhere((c) => identical(c, chapter));
    for (var i = index; i >= 0; i--) {
      if (_allChapters[i].level == 0) return _allChapters[i];
    }
    return _chapters.isNotEmpty ? _chapters.first : chapter;
  }

  /// 构建垂直Tab按钮（仅图标）
  ///
  /// 颜色层级：
  /// - 未选中：灰色背景（与页面有明显区分）
  /// - 选中：主题色背景（与右侧内容框同色）
  Widget _buildVerticalTab(int index, IconData icon,
      {required Color selectedColor,
      required Color unselectedColor,
      bool disabled = false}) {
    final isSelected = _tabController?.index == index;
    return InkWell(
      onTap: disabled ? null : () => _tabController?.animateTo(index),
      child: Container(
        width: 44,
        padding: const EdgeInsets.symmetric(vertical: 12),
        color: isSelected ? selectedColor : unselectedColor,
        child: Icon(
          icon,
          size: 24,
          color: disabled
              ? Theme.of(context).colorScheme.onSurface.withAlpha(90)
              : isSelected
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 构建 HTML 渲染组件（统一启用 SVG 图片与错误兜底）
  ///
  /// [onLinkTap] 非空时启用链接点击跳转（正文原文用；缩写/译文不传）。
  Widget _buildHtml(String html, {void Function(String href)? onLinkTap}) {
    return HtmlWidget(
      html,
      textStyle: _contentTextStyle,
      factoryBuilder: () => SvgAwareWidgetFactory(),
      onErrorBuilder: htmlErrorBuilder,
      onTapUrl: onLinkTap == null
          ? null
          : (url) {
              onLinkTap(url);
              return true;
            },
    );
  }

  /// 构建缩写内容视图
  ///
  /// 将Markdown格式的缩写转换为HTML并渲染
  /// 使用flutter_widget_from_html_core组件显示，支持丰富的文本样式
  Widget _buildSummaryContent() {
    // 扫描版正在逐页识别文字 / 正在根据识别结果生成缩写
    if (_ocrRunning) return _buildOcrProgressView();
    if (_summaryGenerating) {
      return _buildProgressView(AppLocalizations.of(context)!.readerAbbreviating);
    }

    // 章节较短，无需缩写
    if (_contentTooShort) {
      return _buildNoAbbreviationView();
    }

    // 显示已缓存的缩写
    if (_summaryChapter != null && _summaryChapter!.abbreviation != null) {
      final htmlContent = md.markdownToHtml(_summaryChapter!.abbreviation!);
      return _buildNormalSummaryView(htmlContent);
    }

    // 无缓存缩写，显示空状态
    return _buildEmptySummaryView();
  }

  /// 章节较短无需缩写视图
  ///
  /// 章节内容不超过一页时显示，提示用户直接阅读原文。
  Widget _buildNoAbbreviationView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          AppLocalizations.of(context)!.readerNoAbbreviationShort,
          style: Theme.of(context)
              .textTheme
              .bodyLarge
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }

  /// 正常缩写视图
  ///
  /// 显示已缓存的完整缩写内容
  Widget _buildNormalSummaryView(String htmlContent) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHtml(htmlContent),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 空缩写视图
  ///
  /// 当没有缩写时显示的空状态
  Widget _buildEmptySummaryView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          AppLocalizations.of(context)!.readerNoAbbreviation,
          style: Theme.of(context)
              .textTheme
              .bodyLarge
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }

  /// 扫描版 OCR 进度视图（同时用于缩写/译文 Tab）
  Widget _buildOcrProgressView() {
    final loc = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final value = _ocrTotal > 0 ? _ocrDone / _ocrTotal : null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.document_scanner_outlined,
                size: 56, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              loc.readerOcrPreparing,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: 260,
              child: LinearProgressIndicator(value: value),
            ),
            const SizedBox(height: 12),
            Text(
              _ocrTotal > 0
                  ? loc.readerOcrProgress(_ocrDone, _ocrTotal)
                  : loc.readerOcrProgress(0, 0),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 通用进度提示视图（如生成缩写）
  Widget _buildProgressView(String message) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 打字动画指示器（用于译文流式生成时展示）
  Widget _buildTypingIndicator() {
    return Row(
      children: [
        _typingDot(),
        const SizedBox(width: 4),
        _typingDot(),
        const SizedBox(width: 4),
        _typingDot(),
      ],
    );
  }

  Widget _typingDot() {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary,
        shape: BoxShape.circle,
      ),
    );
  }

  /// 构建译文视图
  Widget _buildTranslationView() {
    final loc = AppLocalizations.of(context)!;
    // 如果译文Tab被禁用，显示提示
    if (_translationTabDisabled) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.translate,
                  size: 64, color: Theme.of(context).colorScheme.outline),
              const SizedBox(height: 16),
              Text(
                loc.readerSameLanguageNoTranslation,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
              const SizedBox(height: 8),
              Text(
                loc.readerNoTranslationNeeded,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.outline,
                    ),
              ),
            ],
          ),
        ),
      );
    }

    // 扫描版正在逐页识别文字，先展示 OCR 进度
    if (_ocrRunning) return _buildOcrProgressView();

    // 翻译中或已有流式内容时，显示流式视图
    if (_isTranslating || _streamingTranslation.isNotEmpty) {
      return _buildStreamingTranslationView();
    }

    // 有译文内容（翻译完成后的最终显示）
    if (_translationContent != null && _translationContent!.isNotEmpty) {
      // AI返回的是HTML内容，直接渲染，无需Markdown转换
      return _buildTranslationHtmlView(_translationContent!);
    }

    // 无译文（翻译启动中）
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              loc.readerTranslating,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      ),
    );
  }

  /// 流式译文视图
  Widget _buildStreamingTranslationView() {
    final htmlContent = _cleanCodeBackslashes(_streamingTranslation);
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          controller: _translationScrollController,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHtml(htmlContent),
                  const SizedBox(height: 16),
                  _buildTypingIndicator(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 译文HTML渲染视图
  Widget _buildTranslationHtmlView(String htmlContent) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          controller: _translationScrollController,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHtml(htmlContent),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 构建原文视图
  ///
  /// 根据书籍格式显示不同的原文内容：
  /// - PDF：使用 PdfReadingView 逐页渲染页面图像与统一翻页手势
  /// - EPUB/其他：使用HtmlWidget组件渲染HTML内容
  Widget _buildOriginalTextView() {
    if (_isPdf && widget.filePath != null) {
      return PdfReadingView(
        filePath: widget.filePath!,
        controller: _pdfReader!,
        onPageChanged: _onPdfPageChanged,
        fitMode: _pdfFitMode,
      );
    }

    // EPUB 竖排：writing-mode: vertical-rl/lr，改用 tategaki 竖排渲染
    if (_isVertical && _plainText.isNotEmpty) {
      return LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            controller: _originalScrollController,
            child: Center(
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                child: VerticalText(
                  _plainText,
                  style: VerticalTextStyle(
                    baseStyle: TextStyle(
                      fontSize: _readerFontSize * _verticalScale,
                      height: _readerLineHeight,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    }

    // EPUB 分页：HTML 按块级元素切页，保留排版
    if (_content.isNotEmpty) {
      return PagedReadingView(controller: _reader, onLinkTap: _onLinkTap);
    }

    // EPUB/其他格式：显示 HTML 内容（背景由父 Container 提供）
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          controller: _originalScrollController,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.all(8),
              // 样式已内联到 HTML（EPUB 的 CSS 与图片已转 data URI），
              // textStyle 仅作为无内联样式时的兜底，不影响 EPUB 原有排版。
              child: _buildHtml(_content, onLinkTap: _onLinkTap),
            ),
          ),
        );
      },
    );
  }

  /// 保存当前阅读位置（章节 + 页码），供下次从书架打开时续读
  ///
  /// 开头页不属于任何章节，按 -1 保存，与第一章（0）区分。
  void _saveReadingPosition() {
    final book = widget.book;
    if (book == null) return;

    final int page;
    final int chapterKey;
    if (_isPdf) {
      // PDF 页码为全书页码（1 基），统一转成 0 起存储；章节按当前页归属
      final position = pdfReadingPositionFor(
        chapters: _chapters,
        page: _pdfReader?.currentPage ?? 1,
        totalPages: _pdfReader?.totalPages ?? 0,
      );
      page = position.pageIndex;
      chapterKey = position.chapterIndex;
    } else {
      // 换章内容加载中控制器仍是旧章页码，按新章首页记录，避免串位
      page = _switchingChapter ? 0 : _reader.currentPage;
      chapterKey = _showingOpening ? -1 : _currentIndex;
    }

    // 与已写入的位置相同则跳过，避免翻页时反复写文件
    if (_savedChapterIndex == chapterKey && _savedPageIndex == page) {
      return;
    }
    _savedChapterIndex = chapterKey;
    _savedPageIndex = page;

    final progress = _computeProgress(page, chapterKey);
    _log.d('ChapterScreen',
        '保存阅读位置: 章节 $chapterKey 页 $page 进度 ${progress.toStringAsFixed(3)}');
    BookService()
        .saveReadingPosition(book.id, chapterKey, page, progress: progress);
  }

  /// 全书阅读进度（0.0~1.0）
  ///
  /// PDF 直接按「全书页码 / 总页数」；EPUB 按「已读章节 + 当前章节内页占比」。
  /// 开头页位于全书最前面，进度固定为 0。
  double _computeProgress(int page, int chapterIndex) {
    if (_isPdf) {
      final totalPages = _pdfReader?.totalPages ?? 0;
      return pdfReadingProgress(page, totalPages);
    }
    if (chapterIndex < 0) return 0;
    final total = _chapters.length;
    if (total <= 0) return 0;
    final pagesInChapter = _reader.totalPages <= 0 ? 1 : _reader.totalPages;
    final fraction = (page / pagesInChapter).clamp(0.0, 1.0);
    return ((chapterIndex + fraction) / total).clamp(0.0, 1.0);
  }

  /// 翻页后延迟保存阅读位置（防抖，避免每翻一页都写文件）
  void _scheduleSaveReadingPosition() {
    _savePositionTimer?.cancel();
    _savePositionTimer = Timer(const Duration(seconds: 2), _saveReadingPosition);
  }

  /// 分页控制器到达章节边界时的回调：翻到相邻章节
  ///
  /// 向后翻章落在新章首页；向前翻章落在上一章末页。
  /// 开头页（目录/版权等前置页）是第一章之前的一段：
  /// 第一章首页向前翻 → 开头页末页；开头页末页向后翻 → 第一章首页。
  void _onReaderBoundary(int delta) {
    if (_showingOpening) {
      // 开头页之前没有内容，向前翻不做事
      if (delta > 0) _navigateToChapter(0);
      return;
    }
    if (delta < 0 && _currentIndex == 0) {
      _openOpeningPage(lastPage: true);
      return;
    }
    _navigateToChapter(_currentIndex + delta, lastPage: delta < 0);
  }

  /// 打开书籍开头页（封面/目录/版权页等未列入章节的前置页）
  ///
  /// [lastPage] 为 true 时定位到开头页末页（从第一章首页向前翻时使用）。
  /// 优先复用 BookScreen 传入的开头内容，避免每次回到开头都重新解压解析。
  Future<void> _openOpeningPage({bool lastPage = false}) async {
    if (_switchingChapter) return;

    // 记录离开第一章时的位置（此时仍属于第一章，尚未进入开头页）
    _saveReadingPosition();

    if (widget.openingContent != null && widget.openingContent!.isNotEmpty) {
      _applyOpeningContent(
        widget.openingContent!,
        fonts: widget.openingFonts ?? const [],
        isVertical: widget.openingIsVertical,
        plainText: widget.openingPlainText,
        lastPage: lastPage,
      );
      return;
    }

    final filePath = widget.filePath;
    if (filePath == null) return;
    final parser = FormatRegistry.getParser(_getFileExtension(filePath));
    if (parser == null) return;

    _switchingChapter = true;
    try {
      final opening = await parser.getOpeningContent(filePath);
      if (!mounted) return;
      if (opening == null || opening.html.isEmpty) return;
      _applyOpeningContent(
        opening.html,
        fonts: opening.fonts,
        isVertical: opening.isVertical,
        plainText: opening.plainText,
        lastPage: lastPage,
      );
    } catch (e) {
      _log.e('ChapterScreen', '加载书籍开头页失败', e);
    } finally {
      _switchingChapter = false;
    }
  }

  /// 用开头页内容替换当前正文，并交给分页控制器渲染
  void _applyOpeningContent(
    String html, {
    required List<EmbeddedFont> fonts,
    required bool isVertical,
    required String plainText,
    required bool lastPage,
  }) {
    _loadEmbeddedFonts(fonts);

    setState(() {
      _showingOpening = true;
      _content = html;
      _isVertical = isVertical;
      _plainText = plainText;
      _title = widget.book?.title ?? widget.chapterTitle;
      _summaryChapter = null;
      _translationContent = null;
      _streamingTranslation = '';
      _isTranslating = false;
      _errorKind = null;
      _errorDetail = null;
    });
    _checkContentLength();
    final target = lastPage ? PagedOpenTarget.last : PagedOpenTarget.first;
    final paginator = _paginator;
    paginator?.provideContent(
      -1,
      RenderedContent(
        html,
        fonts: fonts,
        isVertical: isVertical,
        plainText: plainText,
      ),
    );
    paginator?.setPriority(-1);

    final cached = paginator?.pagesFor(-1);
    if (cached != null && cached.pages.isNotEmpty && !isVertical) {
      _readerChapterIndex = -1;
      _reader.openPages(
        cached.pages,
        target: target,
        pageStartBlocks: cached.pageStartBlocks,
        blockTexts: cached.blockTexts,
      );
      _appliedPagesRevision = paginator!.revisionFor(-1);
    } else {
      _readerChapterIndex = -1;
      _reader.open(html, target: target);
    }
    _updateBookPaging();
  }

  /// 分页控制器状态变化：仅在页码/总页数变化时延迟保存阅读位置
  ///
  /// 定位中（已换章但未定位到目标页）不保存，避免把临时页码写进存储。
  void _onReaderChanged() {
    if (!mounted || _reader.isPositioning) return;
    // 可视章节测完后回填给后台分页器（全书页码据此计算）
    _adoptVisibleChapter();
    if (_reader.currentPage == _observedPage &&
        _reader.totalPages == _observedTotal) {
      return;
    }
    _observedPage = _reader.currentPage;
    _observedTotal = _reader.totalPages;
    _scheduleSaveReadingPosition();
  }

  /// 在本页内切换到指定章节（不触发页面路由，避免页面切换动画）
  ///
  /// 切换逻辑：
  /// - 更新当前章节索引与标题
  /// - 保留当前内容、后台加载新章节内容，加载完成后替换（避免闪动）
  /// - 重置摘要/译文等状态
  ///
  /// 注意：只导航到第一级章节（level=0）
  void _navigateToChapter(int index, {bool lastPage = false, String? anchor}) {
    if (index < 0 || index >= _chapters.length) return;
    // 上一次切章的内容还没加载完：忽略本次请求，避免基于旧章页码再跳一章
    if (_switchingChapter) return;

    // 记录离开前的阅读位置，供下次续读
    _saveReadingPosition();

    // 注销旧章节的译文回调
    _summaryService.unregisterTranslationCallback(widget.bookId, _currentIndex);

    _currentIndex = index;
    _title = _chapters[index].title;

    final target = lastPage
        ? PagedOpenTarget.last
        : (anchor != null ? PagedOpenTarget.atAnchor(anchor) : PagedOpenTarget.first);

    setState(() {
      // 保留 _content（旧章节内容）直到新内容加载完成，后台加载无闪动
      _showingOpening = false;
      _summaryChapter = null;
      _translationContent = null;
      _streamingTranslation = '';
      _isTranslating = false;
      _errorKind = null;
      _errorDetail = null;
    });

    final paginator = _paginator;
    paginator?.setPriority(index);
    final cached = paginator?.pagesFor(index);

    if (cached != null && cached.pages.isNotEmpty) {
      // 后台分页已完成该章：直接采用缓存页列表，省去测量等待（跨章无白屏）
      setState(() {
        _content = paginator!.htmlFor(index) ??
            cached.pages.expand((page) => page).join();
        _isVertical = false;
        _plainText = '';
      });
      _checkContentLength();
      _readerChapterIndex = index;
      _reader.openPages(
        cached.pages,
        target: target,
        pageStartBlocks: cached.pageStartBlocks,
        blockTexts: cached.blockTexts,
      );
      _appliedPagesRevision = paginator!.revisionFor(index);
      _switchingChapter = false;
      _updateBookPaging();
      _resetScrollAfterChapterChange();
      _loadAbbreviation();
      return;
    }

    _switchingChapter = true;
    _loadChapterContent(target: target).whenComplete(() {
      if (!mounted) return;
      _switchingChapter = false;
      _updateBookPaging();
    });
    _loadAbbreviation();
  }
}

