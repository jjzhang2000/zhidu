import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhidu/models/app_settings.dart';
import 'package:zhidu/models/chapter.dart';
import 'package:zhidu/widgets/pdf_reading_view.dart';

void main() {
  Chapter chapterAt(int index, int startPage, int endPage) => Chapter(
        index: index,
        title: '第$index章',
        location: ChapterLocation(startPage: startPage, endPage: endPage),
      );

  group('PdfReadingController', () {
    test('以续读的全书页码初始化（恢复阅读位置）', () {
      final controller = PdfReadingController(initialPage: 46);

      expect(controller.currentPage, 46);
      expect(controller.totalPages, 0);

      controller.dispose();
    });

    test('update 只在页码或总页数变化时通知', () {
      final controller = PdfReadingController();
      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.update(1, 100); // 总页数首次就绪
      expect(notifications, 1);
      expect(controller.totalPages, 100);

      controller.update(1, 100); // 无变化，不通知
      expect(notifications, 1);

      controller.update(2, 100); // 页码变化
      expect(notifications, 2);
      expect(controller.currentPage, 2);

      controller.dispose();
    });

    test('跳转请求只被消费一次', () {
      final controller = PdfReadingController();
      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.jumpToPage(12);
      expect(notifications, 1);
      expect(controller.takePendingJump(), 12);
      expect(controller.takePendingJump(), isNull);

      controller.dispose();
    });
  });

  group('PDF 阅读视图：翻页边界', () {
    test('中间页可以向两个方向翻页', () {
      expect(pdfPageAfterTurn(0, 1, 5), 1);
      expect(pdfPageAfterTurn(3, -1, 5), 2);
    });

    test('全书首页向前、末页向后不再翻页', () {
      expect(pdfPageAfterTurn(0, -1, 5), isNull);
      expect(pdfPageAfterTurn(4, 1, 5), isNull);
    });

    test('总页数为 0 时不翻页', () {
      expect(pdfPageAfterTurn(0, 1, 0), isNull);
    });
  });

  group('PDF 阅读视图：窗口尺寸变化', () {
    test('按宽高较小比例整页适应', () {
      final size = quantizedPdfPageSize(const Size(800, 600), 600, 800);

      expect(size.width, 450);
      expect(size.height, 600);
    });

    test('窗口小幅变化不会触发新的渲染尺寸', () {
      final base = quantizedPdfPageSize(const Size(800, 600), 600, 800);
      final resized = quantizedPdfPageSize(const Size(810, 605), 600, 800);

      expect(resized, base);
    });

    test('窗口明显变大时按步进放大渲染尺寸', () {
      final base = quantizedPdfPageSize(const Size(800, 600), 600, 800);
      final larger = quantizedPdfPageSize(const Size(1000, 750), 600, 800);

      expect(larger.width, greaterThan(base.width));
    });

    test('缩放不超过最大 DPI', () {
      final size = quantizedPdfPageSize(const Size(10000, 10000), 100, 100);

      expect(size.width, lessThanOrEqualTo(100 * 300 / 72 + 0.001));
    });

    test('页面尺寸无效时返回原约束', () {
      const biggest = Size(800, 600);
      expect(quantizedPdfPageSize(biggest, 0, 800), biggest);
      expect(quantizedPdfPageSize(Size.zero, 600, 800), Size.zero);
    });
  });

  group('PDF 阅读视图：点击翻页区域', () {
    test('页面在视图中水平居中（整页 contain 后两侧留白）', () {
      // 1000×800 视图、400×800 页面，页边距 16/12：
      // 可用区域 968×776，高度受限 → 显示宽 400*0.97=388，居中左边界 306
      final span = pdfPageHorizontalSpan(
        const Size(1000, 800),
        400,
        800,
      );

      expect(span.width, closeTo(388, 0.001));
      expect(span.left, closeTo(306, 0.001));
    });

    test('宽页面按宽度受限时左右仅剩页边距', () {
      final span = pdfPageHorizontalSpan(const Size(1000, 800), 2000, 300);

      expect(span.width, closeTo(968, 0.001));
      expect(span.left, closeTo(16, 0.001));
    });

    test('页面尺寸无效时退化为整个视图', () {
      final span = pdfPageHorizontalSpan(const Size(1000, 800), 0, 800);

      expect(span.left, 0);
      expect(span.width, 1000);
    });

    test('按页面左/右 1/3 翻页，中间 1/3 不翻页', () {
      // 页面占据 300~600，左 1/3 边界 400、右 1/3 边界 500
      expect(pdfClickTurnDelta(dx: 350, pageLeft: 300, pageWidth: 300), -1);
      expect(pdfClickTurnDelta(dx: 450, pageLeft: 300, pageWidth: 300), 0);
      expect(pdfClickTurnDelta(dx: 550, pageLeft: 300, pageWidth: 300), 1);
    });

    test('页面外侧留白按所在侧翻页', () {
      expect(pdfClickTurnDelta(dx: 100, pageLeft: 300, pageWidth: 300), -1);
      expect(pdfClickTurnDelta(dx: 900, pageLeft: 300, pageWidth: 300), 1);
    });

    test('页面宽度无效时不翻页', () {
      expect(pdfClickTurnDelta(dx: 100, pageLeft: 100, pageWidth: 0), 0);
    });
  });

  group('PDF 阅读视图：页面适配方式', () {
    test('宽度适配下页面占满可用宽度（仅保留页边距）', () {
      final span = pdfPageHorizontalSpan(
        const Size(1000, 800),
        400,
        800,
        fitMode: PdfPageFitMode.width,
      );

      expect(span.left, 16);
      expect(span.width, 968);
    });

    test('整页适配与宽度适配对同一窗口给出不同显示宽度', () {
      final contain = pdfPageHorizontalSpan(
        const Size(1000, 800),
        400,
        800,
      );
      final width = pdfPageHorizontalSpan(
        const Size(1000, 800),
        400,
        800,
        fitMode: PdfPageFitMode.width,
      );

      expect(width.width, greaterThan(contain.width));
    });
  });

  group('PDF 阅读视图：宽度适配页内滚动', () {
    test('页内滚动返回目标位置', () {
      expect(
        pdfVerticalScrollTarget(pixels: 200, maxScrollExtent: 900, delta: 100),
        300,
      );
      expect(
        pdfVerticalScrollTarget(pixels: 200, maxScrollExtent: 900, delta: -100),
        100,
      );
    });

    test('滚动超出剩余距离时停在页面边界', () {
      expect(
        pdfVerticalScrollTarget(pixels: 850, maxScrollExtent: 900, delta: 100),
        900,
      );
      expect(
        pdfVerticalScrollTarget(pixels: 50, maxScrollExtent: 900, delta: -100),
        0,
      );
    });

    test('已在页底/页顶时返回 null（应翻页）', () {
      expect(
        pdfVerticalScrollTarget(pixels: 900, maxScrollExtent: 900, delta: 100),
        isNull,
      );
      expect(
        pdfVerticalScrollTarget(pixels: 0, maxScrollExtent: 900, delta: -100),
        isNull,
      );
    });

    test('页面无需滚动（整页可见）时返回 null', () {
      expect(
        pdfVerticalScrollTarget(pixels: 0, maxScrollExtent: 0, delta: 100),
        isNull,
      );
    });
  });

  group('PDF 阅读视图：页边界防误翻页', () {
    const dwell = Duration(milliseconds: 350);

    test('首次到达边界只记录，不翻页', () {
      final decision = pdfBoundaryTurnDecision(
        direction: 1,
        boundaryDirection: null,
        boundaryAge: null,
        dwell: dwell,
      );

      expect(decision.record, isTrue);
      expect(decision.turn, isFalse);
    });

    test('刚到达边界后短时间内继续滚动不翻页', () {
      final decision = pdfBoundaryTurnDecision(
        direction: 1,
        boundaryDirection: 1,
        boundaryAge: const Duration(milliseconds: 80),
        dwell: dwell,
      );

      expect(decision.record, isFalse);
      expect(decision.turn, isFalse);
    });

    test('停留超过阈值后继续滚动才翻页', () {
      final decision = pdfBoundaryTurnDecision(
        direction: 1,
        boundaryDirection: 1,
        boundaryAge: const Duration(milliseconds: 500),
        dwell: dwell,
      );

      expect(decision.record, isFalse);
      expect(decision.turn, isTrue);
    });

    test('滚动方向改变时重新记录，不翻页', () {
      final decision = pdfBoundaryTurnDecision(
        direction: -1,
        boundaryDirection: 1,
        boundaryAge: const Duration(milliseconds: 500),
        dwell: dwell,
      );

      expect(decision.record, isTrue);
      expect(decision.turn, isFalse);
    });
  });

  group('PDF 阅读视图：深色模式压暗', () {
    test('浅色模式不压暗页面', () {
      expect(pdfDarkModeDimFilter(Brightness.light), isNull);
    });

    test('深色模式返回压暗滤镜', () {
      expect(pdfDarkModeDimFilter(Brightness.dark), isNotNull);
    });
  });

  group('PDF 页码、章节与进度', () {
    final chapters = [
      chapterAt(0, 1, 9),
      chapterAt(1, 10, 20),
      chapterAt(2, 21, 30),
    ];

    test('页码定位到所属章节', () {
      expect(pdfChapterIndexForPage(chapters, 1), 0);
      expect(pdfChapterIndexForPage(chapters, 9), 0);
      expect(pdfChapterIndexForPage(chapters, 10), 1);
      expect(pdfChapterIndexForPage(chapters, 30), 2);
    });

    test('页码落在章节缝隙时取最近的已开始章节', () {
      final withGap = [chapterAt(0, 1, 5), chapterAt(1, 9, 20)];

      expect(pdfChapterIndexForPage(withGap, 6), 0);
      expect(pdfChapterIndexForPage(withGap, 8), 0);
    });

    test('无章节时返回 -1', () {
      expect(pdfChapterIndexForPage(const [], 3), -1);
    });

    test('保存位置：全书页码转成章节索引与 0 基页索引', () {
      final position = pdfReadingPositionFor(
        chapters: chapters,
        page: 15,
        totalPages: 30,
      );

      expect(position.chapterIndex, 1);
      expect(position.pageIndex, 14);
    });

    test('保存位置：页码按总页数钳制', () {
      final position = pdfReadingPositionFor(
        chapters: chapters,
        page: 99,
        totalPages: 30,
      );

      expect(position.pageIndex, 29);
      expect(position.chapterIndex, 2);
    });

    test('进度按全书页码计算', () {
      expect(pdfReadingProgress(0, 10), 0.1);
      expect(pdfReadingProgress(9, 10), 1.0);
      expect(pdfReadingProgress(0, 0), 0);
    });
  });
}
