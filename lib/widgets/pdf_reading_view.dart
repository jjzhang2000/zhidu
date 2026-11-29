// PDF 分页阅读视图
//
// 与 EPUB 的分页阅读对齐：PageView 逐页展示 PDF 页面图像，点击左右 1/3、
// 方向键、鼠标滚轮、滑动越界统一翻页；页码使用全书页码，章节只是页码范围。
// 文档只打开一次，窗口尺寸变化只重算渲染缩放，不重新分页。
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import '../models/app_settings.dart';
import '../models/chapter.dart';

/// PDF 阅读控制器
///
/// 持有全书当前页与总页数，并接收外部（目录/续读）跳转请求；
/// 页面状态与跳转请求都通过 [ChangeNotifier] 通知视图。
class PdfReadingController extends ChangeNotifier {
  PdfReadingController({int initialPage = 1}) : _currentPage = initialPage;

  /// 当前页（1 基全书页码）
  int _currentPage;

  /// 全书总页数（文档加载后才有值）
  int _totalPages = 0;

  /// 待执行的跳转目标（1 基），由视图消费
  int? _pendingJump;

  int get currentPage => _currentPage;

  int get totalPages => _totalPages;

  /// 请求跳到指定页（文档未就绪时挂起，就绪后执行）
  void jumpToPage(int page) {
    _pendingJump = page;
    notifyListeners();
  }

  /// 视图页码变化时回写状态
  void update(int page, int totalPages) {
    var changed = false;
    if (totalPages > 0 && totalPages != _totalPages) {
      _totalPages = totalPages;
      changed = true;
    }
    if (page != _currentPage) {
      _currentPage = page;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// 取出待执行跳转（无则返回 null）
  int? takePendingJump() {
    final jump = _pendingJump;
    _pendingJump = null;
    return jump;
  }
}

/// 全书页码（1 基）→ 顶层章节索引
///
/// 页码不落在任何章节区间内（书签缝隙）时取最近的已开始章节；
/// 章节为空时返回 -1。
int pdfChapterIndexForPage(List<Chapter> chapters, int page) {
  if (chapters.isEmpty) return -1;
  var result = 0;
  for (var i = 0; i < chapters.length; i++) {
    final start = chapters[i].location.startPage ?? 1;
    final end = chapters[i].location.endPage ?? start;
    if (page >= start && page <= end) return i;
    if (start <= page) result = i;
  }
  return result;
}

/// 保存阅读位置用的（章节索引, 0 基全书页索引）
///
/// 页码按总页数钳制，避免文档页数变化后越界；章节索引取当前页所属章节。
({int chapterIndex, int pageIndex}) pdfReadingPositionFor({
  required List<Chapter> chapters,
  required int page,
  required int totalPages,
}) {
  final pageIndex =
      totalPages > 0 ? (page - 1).clamp(0, totalPages - 1) : page - 1;
  final index = pdfChapterIndexForPage(chapters, page);
  return (chapterIndex: index < 0 ? 0 : index, pageIndex: pageIndex);
}

/// PDF 全书阅读进度（0.0~1.0）：当前页 / 总页数
double pdfReadingProgress(int pageIndex, int totalPages) {
  if (totalPages <= 0) return 0;
  return ((pageIndex + 1) / totalPages).clamp(0.0, 1.0);
}

/// 翻页后的目标页（0 基）；越界返回 null（全书首页/末页不再翻页）
int? pdfPageAfterTurn(int currentIndex, int delta, int totalPages) {
  final target = currentIndex + delta;
  if (totalPages <= 0 || target < 0 || target >= totalPages) return null;
  return target;
}

/// 整页适应（contain）的量化渲染尺寸
///
/// 取宽高缩放比的较小值，按 [scaleSteps] 步进量化（默认 5%），
/// 拖动窗口时小幅变化不会触发整页重渲染；同时用 [maximumDpi] 限制上限。
Size quantizedPdfPageSize(
  Size biggestSize,
  double pageWidth,
  double pageHeight, {
  double maximumDpi = 300,
  int scaleSteps = 20,
}) {
  if (pageWidth <= 0 || pageHeight <= 0 || biggestSize.isEmpty) {
    return biggestSize;
  }
  final scale = math.min(
    biggestSize.width / pageWidth,
    biggestSize.height / pageHeight,
  );
  final capped = math.min(scale, maximumDpi / 72);
  final quantized =
      (capped * scaleSteps).round().clamp(1, double.infinity) / scaleSteps;
  return Size(pageWidth * quantized, pageHeight * quantized);
}

/// 页边距（页面渲染与点击区域判定共用，保证几何一致）
const _pdfPagePadding = EdgeInsets.symmetric(horizontal: 16, vertical: 12);

/// 深色模式下 PDF 页面整体的压暗滤镜
///
/// 页面图像由 pdfium 渲染（白底已包含在图像中），无法只压暗纸面背景，
/// 因此对整页做等比压暗（亮度 85%，白底约变为 #D9D9D9）：既降低阅读亮度，
/// 又让图片与压暗后的底色保持轻微差异。浅色模式返回 null（不做处理）。
ColorFilter? pdfDarkModeDimFilter(Brightness brightness) {
  if (brightness != Brightness.dark) return null;
  return const ColorFilter.matrix(<double>[
    0.85, 0, 0, 0, 0,
    0, 0.85, 0, 0, 0,
    0, 0, 0.85, 0, 0,
    0, 0, 0, 1, 0,
  ]);
}

/// 页面在视图中水平显示范围（整页 contain 且居中）
///
/// 点击翻页按「页面实际显示范围」的三分之一判定，而不是整个视图：
/// PDF 页面等比缩放后两侧留白很宽，若按视图判定，页面本身会几乎全部
/// 落在中间死区，导致点击页面左右侧无法翻页。
///
/// 宽度适配下页面占满可用宽度（扣除页边距），左右不再有额外留白。
({double left, double width}) pdfPageHorizontalSpan(
  Size viewport,
  double pageWidth,
  double pageHeight, {
  EdgeInsets padding = _pdfPagePadding,
  PdfPageFitMode fitMode = PdfPageFitMode.contain,
}) {
  final availableWidth =
      (viewport.width - padding.horizontal).clamp(0.0, double.infinity);
  if (fitMode == PdfPageFitMode.width) {
    return (left: padding.left, width: availableWidth);
  }
  final availableHeight =
      (viewport.height - padding.vertical).clamp(0.0, double.infinity);
  if (pageWidth <= 0 ||
      pageHeight <= 0 ||
      availableWidth <= 0 ||
      availableHeight <= 0) {
    return (left: 0.0, width: viewport.width);
  }
  final scale =
      math.min(availableWidth / pageWidth, availableHeight / pageHeight);
  final displayWidth = pageWidth * scale;
  final left = padding.left + (availableWidth - displayWidth) / 2;
  return (left: left, width: displayWidth);
}

/// 点击位置对应的翻页方向
///
/// 页面左 1/3 → 上一页，右 1/3 → 下一页，中间 1/3 不翻页；
/// 页面两侧留白按所在侧处理（左侧留白即上一页、右侧留白即下一页）。
int pdfClickTurnDelta({
  required double dx,
  required double pageLeft,
  required double pageWidth,
}) {
  if (pageWidth <= 0) return 0;
  if (dx < pageLeft + pageWidth / 3) return -1;
  if (dx > pageLeft + pageWidth * 2 / 3) return 1;
  return 0;
}

/// 宽度适配下页面内纵向滚动的目标位置
///
/// 返回 null 表示已到页面顶部/底部（或页面无需滚动），调用方应翻页。
double? pdfVerticalScrollTarget({
  required double pixels,
  required double maxScrollExtent,
  required double delta,
}) {
  if (maxScrollExtent <= 0 || delta == 0) return null;
  if (delta > 0) {
    if (pixels >= maxScrollExtent - 0.5) return null;
    return math.min(pixels + delta, maxScrollExtent);
  }
  if (pixels <= 0.5) return null;
  return math.max(pixels + delta, 0);
}

/// 页面边界处的翻页判定
///
/// 到达页边界时不立即翻页：需要在同一方向继续滚动、且距首次到达边界已超过
/// [dwell]，才允许翻页，避免快速滚动经过边界时突然跳跃翻页。
/// [record] 表示这是到达边界的第一个事件，调用方应记录当前时间与方向。
({bool record, bool turn}) pdfBoundaryTurnDecision({
  required int direction,
  required int? boundaryDirection,
  required Duration? boundaryAge,
  required Duration dwell,
}) {
  if (boundaryAge == null || boundaryDirection != direction) {
    return (record: true, turn: false);
  }
  return (record: false, turn: boundaryAge >= dwell);
}

/// PDF 分页阅读视图
class PdfReadingView extends StatefulWidget {
  /// PDF 文件路径
  final String filePath;

  /// 阅读控制器（页码状态与跳转）
  final PdfReadingController controller;

  /// 当前页变化回调（1 基全书页码），用于同步章节标题与保存位置
  final ValueChanged<int>? onPageChanged;

  /// 页面适配方式（整页 / 宽度）
  final PdfPageFitMode fitMode;

  const PdfReadingView({
    super.key,
    required this.filePath,
    required this.controller,
    this.onPageChanged,
    this.fitMode = PdfPageFitMode.contain,
  });

  @override
  State<PdfReadingView> createState() => _PdfReadingViewState();
}

class _PdfReadingViewState extends State<PdfReadingView>
    with AutomaticKeepAliveClientMixin {
  /// 鼠标滚轮翻页的最小间隔：一次手势会产生连续多个信号，需节流
  static const _wheelInterval = Duration(milliseconds: 180);

  /// 滑动越界判定阈值：越过全书边界超过该像素才翻页，避免回弹抖动误触发
  static const _boundaryThreshold = 12.0;

  /// 翻页动画时长
  static const _turnDuration = Duration(milliseconds: 220);

  /// 宽度适配下方向键（↑/↓）每次滚动的距离
  static const _keyScrollStep = 100.0;

  /// 到达页边界后需要继续滚动的停留时长，超时才翻页
  ///
  /// 快速滚动经过边界时事件集中在很短时间内，不会触发翻页；停下来后
  /// 再继续滚动才视为「有意翻页」。
  static const _boundaryDwell = Duration(milliseconds: 350);

  PdfDocument? _document;
  PageController? _pageController;
  Object? _error;

  DateTime? _lastWheelAt;

  /// 本次手势是否还可触发边界翻页（触发一次后置 false，新手势重新置 true）
  bool _boundaryArmed = true;

  /// 本次手势累计的越界距离
  double _overscrollAccum = 0;

  /// 按下位置与指针 id，用于判定一次点击（而非拖动）
  Offset? _tapDownPosition;
  int? _tapPointer;

  /// 宽度适配下各页的纵向滚动控制器（按全书页索引缓存）
  final Map<int, ScrollController> _pageScrollControllers = {};

  /// 宽度适配下翻页后需要停在页面底部的页索引（向前翻页时使用）
  int? _pendingBottomPage;

  /// 阅读区最新尺寸（PgUp/PgDn 的滚动距离依赖窗口高度）
  Size _viewport = Size.zero;

  /// 首次到达页边界的时间与方向（宽度适配下用于防误翻页）
  DateTime? _pageBoundaryAt;
  int _pageBoundaryDirection = 0;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _openDocument();
  }

  @override
  void didUpdateWidget(covariant PdfReadingView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切换适配方式后旧的滚动位置不再适用，重建滚动控制器
    if (oldWidget.fitMode != widget.fitMode) {
      final stale = List<ScrollController>.of(_pageScrollControllers.values);
      _pageScrollControllers.clear();
      _pendingBottomPage = null;
      _resetPageBoundary();
      // 等旧页面卸载后再释放，避免滚动组件仍在挂载时被销毁
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final controller in stale) {
          controller.dispose();
        }
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _disposePageScrollControllers();
    _pageController?.dispose();
    _document?.dispose();
    super.dispose();
  }

  void _disposePageScrollControllers() {
    for (final controller in _pageScrollControllers.values) {
      controller.dispose();
    }
    _pageScrollControllers.clear();
  }

  /// 宽度适配下当前页的纵向滚动控制器（按需创建）
  ScrollController _pageScrollController(int index) =>
      _pageScrollControllers.putIfAbsent(index, () => ScrollController());

  /// 打开文档（整本书只打开一次，窗口尺寸变化不重新加载）
  Future<void> _openDocument() async {
    try {
      final document = await PdfDocument.openFile(widget.filePath);
      if (!mounted) {
        await document.dispose();
        return;
      }
      final totalPages = document.pages.length;
      if (totalPages == 0) {
        await document.dispose();
        setState(() => _error = AppLocalizations.of(context)!.pdfNoPages);
        return;
      }
      final initialPage = widget.controller.currentPage.clamp(1, totalPages);
      _document = document;
      _pageController = PageController(initialPage: initialPage - 1);
      widget.controller.update(initialPage, totalPages);
      setState(() {});
      _consumePendingJump();
      widget.onPageChanged?.call(initialPage);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  void _onControllerChanged() {
    // 文档未就绪时保留跳转请求，由 _openDocument 统一消费
    if (_document == null) return;
    final jump = widget.controller.takePendingJump();
    if (jump == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _performJump(jump));
  }

  void _consumePendingJump() {
    final jump = widget.controller.takePendingJump();
    if (jump != null) _performJump(jump);
  }

  /// 执行跳转（目录点击、续读）
  void _performJump(int page) {
    if (!mounted) return;
    final pageController = _pageController;
    final totalPages = _document?.pages.length ?? 0;
    if (pageController == null || !pageController.hasClients || totalPages == 0) {
      return;
    }
    final target = page.clamp(1, totalPages) - 1;
    if (pageController.page?.round() == target) return;
    pageController.jumpToPage(target);
  }

  /// 翻页（章内与跨章统一入口，章节只是页码范围）
  ///
  /// [alignBottom] 为 true 时，翻页后新页停在底部（宽度适配下向上滚动到上一页末）。
  void _turnPage(int delta, {bool alignBottom = false}) {
    final pageController = _pageController;
    final totalPages = _document?.pages.length ?? 0;
    if (pageController == null || !pageController.hasClients || totalPages == 0) {
      return;
    }
    final current =
        (pageController.page ?? (widget.controller.currentPage - 1).toDouble())
            .round();
    final target = pdfPageAfterTurn(current, delta, totalPages);
    if (target == null) return;
    _pendingBottomPage = alignBottom ? target : null;
    pageController.animateToPage(
      target,
      duration: _turnDuration,
      curve: Curves.easeOutCubic,
    );
  }

  void _onPageChanged(int index) {
    final totalPages = _document?.pages.length ?? 0;
    widget.controller.update(index + 1, totalPages);
    widget.onPageChanged?.call(index + 1);
    // 翻页后页面位置已变化，页边界停留状态作废
    _resetPageBoundary();
    if (widget.fitMode == PdfPageFitMode.width) {
      _alignPageScroll(index, toBottom: _pendingBottomPage == index);
      _pendingBottomPage = null;
    }
  }

  /// 宽度适配下把指定页滚到顶部或底部（新页从顶部开始，向前翻页停在上一页底部）
  void _alignPageScroll(int index, {required bool toBottom}) {
    if (!_pageScrollControllers.containsKey(index)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = _pageScrollControllers[index];
      if (controller == null || !controller.hasClients) return;
      controller.jumpTo(
        toBottom ? controller.position.maxScrollExtent : 0,
      );
    });
  }

  /// 宽度适配下的纵向滚动
  ///
  /// 页内可滚动时直接滚动；到达页边界后不立即翻页，需要继续滚动且停留超过
  /// [_boundaryDwell] 才翻页，避免快速滚动时突然跳页。
  void _scrollVertically(double delta) {
    final pageController = _pageController;
    if (pageController == null || delta == 0) return;
    final index =
        (pageController.page ?? (widget.controller.currentPage - 1).toDouble())
            .round();
    final controller = _pageScrollControllers[index];
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    final target = pdfVerticalScrollTarget(
      pixels: position.pixels,
      maxScrollExtent: position.maxScrollExtent,
      delta: delta,
    );
    if (target != null) {
      controller.jumpTo(target);
      _resetPageBoundary();
      return;
    }

    final direction = delta > 0 ? 1 : -1;
    final now = DateTime.now();
    final decision = pdfBoundaryTurnDecision(
      direction: direction,
      boundaryDirection: _pageBoundaryDirection == 0
          ? null
          : _pageBoundaryDirection,
      boundaryAge:
          _pageBoundaryAt == null ? null : now.difference(_pageBoundaryAt!),
      dwell: _boundaryDwell,
    );
    if (decision.record) {
      _pageBoundaryAt = now;
      _pageBoundaryDirection = direction;
      return;
    }
    if (!decision.turn) return;
    _resetPageBoundary();
    _turnPage(direction, alignBottom: direction < 0);
  }

  /// 重置页边界停留状态（离开边界或翻页后调用）
  void _resetPageBoundary() {
    _pageBoundaryAt = null;
    _pageBoundaryDirection = 0;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    final loc = AppLocalizations.of(context)!;
    final document = _document;
    if (_error != null) {
      return Center(
        child: _buildMessage(
          _error is String ? _error as String : loc.pdfOpenFailed,
        ),
      );
    }
    if (document == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (document.pages.isEmpty) {
      return Center(child: _buildMessage(loc.pdfNoPages));
    }

    return Listener(
      onPointerSignal: _onPointerSignal,
      child: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          children: [
            NotificationListener<ScrollNotification>(
              onNotification: _onScrollNotification,
              child: LayoutBuilder(
                // 用原始指针事件判定「点击左右 1/3 翻页」，避免手势竞技场被
                // 页面内部组件消费；与 EPUB 分页视图保持一致。
                builder: (context, constraints) {
                  _viewport = constraints.biggest;
                  return Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _onPointerDown,
                    onPointerUp: (event) =>
                        _onPointerUp(event, constraints.biggest),
                    onPointerCancel: (_) {
                      _tapDownPosition = null;
                      _tapPointer = null;
                    },
                    child: PageView.builder(
                      controller: _pageController,
                      // 越界时页面不随拖动位移，靠 OverscrollNotification 判定边界
                      physics: const ClampingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      itemCount: document.pages.length,
                      onPageChanged: _onPageChanged,
                      itemBuilder: (context, index) =>
                          _buildPage(document, index, constraints.biggest),
                    ),
                  );
                },
              ),
            ),
            // 底部页码指示（不拦截点击）
            Positioned(
              left: 0,
              right: 0,
              bottom: 8,
              child: IgnorePointer(
                child: Center(child: _PdfPageIndicator(controller: widget.controller)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 单页渲染
  ///
  /// 整页适配：整页 contain 居中；宽度适配：页面按窗口宽度等比缩放，
  /// 高于窗口时在页内纵向滚动（滚动由滚轮/方向键驱动，见 [_scrollVertically]）。
  Widget _buildPage(PdfDocument document, int index, Size viewport) {
    final page = document.pages[index];
    if (widget.fitMode == PdfPageFitMode.contain) {
      return Padding(
        padding: _pdfPagePadding,
        child: _dimForDarkMode(
          PdfPageView(
            document: document,
            pageNumber: index + 1,
            backgroundColor: Colors.white,
            pageSizeCallback: (biggestSize, page, rotationOverride) =>
                quantizedPdfPageSize(biggestSize, page.width, page.height),
          ),
        ),
      );
    }

    final span = pdfPageHorizontalSpan(
      viewport,
      page.width,
      page.height,
      fitMode: PdfPageFitMode.width,
    );
    return SingleChildScrollView(
      controller: _pageScrollController(index),
      physics: const NeverScrollableScrollPhysics(),
      padding: _pdfPagePadding,
      child: SizedBox(
        width: span.width,
        height: span.width * page.height / page.width,
        child: _dimForDarkMode(
          PdfPageView(
            document: document,
            pageNumber: index + 1,
            backgroundColor: Colors.white,
            pageSizeCallback: (biggestSize, page, rotationOverride) =>
                quantizedPdfPageSize(biggestSize, page.width, page.height),
          ),
        ),
      ),
    );
  }

  /// 深色模式下压暗页面（浅色模式原样返回）
  Widget _dimForDarkMode(Widget child) {
    final filter = pdfDarkModeDimFilter(Theme.of(context).brightness);
    if (filter == null) return child;
    return ColorFiltered(colorFilter: filter, child: child);
  }

  Widget _buildMessage(String message) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.picture_as_pdf_outlined,
            size: 40,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            message,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  /// 记录按下位置，供 [Listener.onPointerUp] 判定是否为点击
  void _onPointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    _tapDownPosition = event.localPosition;
    _tapPointer = event.pointer;
  }

  /// 指针抬起：位移小于触摸阈值视为点击，按页面左右 1/3 翻页
  ///
  /// 点击方向按「页面实际显示范围」（整页 contain 居中后的宽高）划分，
  /// 而不是整个视图：页面等比缩放后两侧留白很宽，按视图划分会让页面
  /// 几乎全部落在中间死区，点击页面左右侧无法翻页。页面外留白按所在侧处理。
  void _onPointerUp(PointerUpEvent event, Size viewport) {
    final down = _tapDownPosition;
    final pointer = _tapPointer;
    _tapDownPosition = null;
    _tapPointer = null;
    if (down == null || pointer != event.pointer) return;
    if ((event.localPosition - down).distance > kTouchSlop) return;

    final document = _document;
    final pageController = _pageController;
    if (document == null || pageController == null) return;
    final index = (pageController.page ??
            (widget.controller.currentPage - 1).toDouble())
        .round();
    if (index < 0 || index >= document.pages.length) return;
    final page = document.pages[index];

    final span = pdfPageHorizontalSpan(
      viewport,
      page.width,
      page.height,
      fitMode: widget.fitMode,
    );
    final delta = pdfClickTurnDelta(
      dx: event.localPosition.dx,
      pageLeft: span.left,
      pageWidth: span.width,
    );
    if (delta != 0) _turnPage(delta);
  }

  /// 处理 PageView 滚动通知：在全书首页/末页继续滑动时不再翻页
  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification ||
        (notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle)) {
      _boundaryArmed = true;
      _overscrollAccum = 0;
    }

    var delta = 0;
    if (notification is OverscrollNotification) {
      _overscrollAccum += notification.overscroll;
      if (_overscrollAccum < -_boundaryThreshold) {
        delta = -1;
      } else if (_overscrollAccum > _boundaryThreshold) {
        delta = 1;
      }
    } else if (notification is ScrollUpdateNotification) {
      final metrics = notification.metrics;
      if (metrics.pixels < metrics.minScrollExtent - _boundaryThreshold) {
        delta = -1;
      } else if (metrics.pixels >
          metrics.maxScrollExtent + _boundaryThreshold) {
        delta = 1;
      }
    }

    if (delta != 0 && _boundaryArmed) {
      _boundaryArmed = false;
      _turnPage(delta);
    }
    return false;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    // 左右箭头始终翻页
    if (key == LogicalKeyboardKey.arrowLeft) {
      _turnPage(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _turnPage(1);
      return KeyEventResult.handled;
    }
    // 宽度适配：↑/↓、PgUp/PgDn 在页内纵向滚动（到边界再翻页）
    if (widget.fitMode == PdfPageFitMode.width) {
      final pageStep = (_viewport.height * 0.9).clamp(1.0, double.infinity);
      if (key == LogicalKeyboardKey.arrowUp) {
        _scrollVertically(-_keyScrollStep);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _scrollVertically(_keyScrollStep);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.pageUp) {
        _scrollVertically(-pageStep);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.pageDown) {
        _scrollVertically(pageStep);
        return KeyEventResult.handled;
      }
    }
    // 整页适配：↑/↓、PgUp/PgDn 翻页（向前 -1，向后 +1）
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.pageUp) {
      _turnPage(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown) {
      _turnPage(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 鼠标滚轮：整页适配翻页，宽度适配在页内纵向滚动（到边界再翻页）
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;

    if (widget.fitMode == PdfPageFitMode.width) {
      _scrollVertically(dy);
      return;
    }

    final now = DateTime.now();
    final last = _lastWheelAt;
    if (last != null && now.difference(last) < _wheelInterval) return;
    _lastWheelAt = now;

    _turnPage(dy > 0 ? 1 : -1);
  }
}

/// 底部页码指示（全书页码）
class _PdfPageIndicator extends StatelessWidget {
  final PdfReadingController controller;

  const _PdfPageIndicator({required this.controller});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final total = controller.totalPages;
        if (total <= 0) return const SizedBox.shrink();
        final page = controller.currentPage.clamp(1, total);
        return Text(
          '$page / $total',
          style: TextStyle(
            fontSize: Theme.of(context).textTheme.bodySmall?.fontSize,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        );
      },
    );
  }
}
