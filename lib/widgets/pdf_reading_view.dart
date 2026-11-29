// PDF 分页阅读视图
//
// 与 EPUB 的分页阅读对齐：PageView 逐页展示 PDF 页面图像，点击左右 1/3、
// 方向键、鼠标滚轮、滑动越界统一翻页；页码使用全书页码，章节只是页码范围。
// 文档只打开一次，窗口尺寸变化只重算渲染缩放，不重新分页。
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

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

/// 页面在视图中水平显示范围（整页 contain 且居中）
///
/// 点击翻页按「页面实际显示范围」的三分之一判定，而不是整个视图：
/// PDF 页面等比缩放后两侧留白很宽，若按视图判定，页面本身会几乎全部
/// 落在中间死区，导致点击页面左右侧无法翻页。
({double left, double width}) pdfPageHorizontalSpan(
  Size viewport,
  double pageWidth,
  double pageHeight, {
  EdgeInsets padding = _pdfPagePadding,
}) {
  final availableWidth =
      (viewport.width - padding.horizontal).clamp(0.0, double.infinity);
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

/// PDF 分页阅读视图
class PdfReadingView extends StatefulWidget {
  /// PDF 文件路径
  final String filePath;

  /// 阅读控制器（页码状态与跳转）
  final PdfReadingController controller;

  /// 当前页变化回调（1 基全书页码），用于同步章节标题与保存位置
  final ValueChanged<int>? onPageChanged;

  const PdfReadingView({
    super.key,
    required this.filePath,
    required this.controller,
    this.onPageChanged,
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

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _openDocument();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _pageController?.dispose();
    _document?.dispose();
    super.dispose();
  }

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
        setState(() => _error = 'PDF 没有可显示的页面');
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
  void _turnPage(int delta) {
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
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    final document = _document;
    if (_error != null) {
      return Center(child: _buildMessage('无法打开 PDF 文件'));
    }
    if (document == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (document.pages.isEmpty) {
      return Center(child: _buildMessage('PDF 没有可显示的页面'));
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
                builder: (context, constraints) => Listener(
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
                        _buildPage(document, index),
                  ),
                ),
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

  /// 单页渲染：整页适应窗口（contain），缩放量化后交给 PdfPageView
  Widget _buildPage(PdfDocument document, int index) {
    return Padding(
      padding: _pdfPagePadding,
      child: PdfPageView(
        document: document,
        pageNumber: index + 1,
        backgroundColor: Colors.white,
        pageSizeCallback: (biggestSize, page, rotationOverride) =>
            quantizedPdfPageSize(biggestSize, page.width, page.height),
      ),
    );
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
    // 左右/上下箭头、PgUp/PgDn 均翻页（向前 -1，向后 +1）
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.arrowUp ||
        event.logicalKey == LogicalKeyboardKey.pageUp) {
      _turnPage(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.arrowDown ||
        event.logicalKey == LogicalKeyboardKey.pageDown) {
      _turnPage(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 鼠标滚轮翻页：向下滚下一页，向上滚上一页
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;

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
