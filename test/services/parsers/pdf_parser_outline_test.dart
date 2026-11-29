import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:zhidu/services/parsers/pdf_parser.dart';

void main() {
  group('PdfParser.chaptersFromOutline', () {
    late PdfParser parser;

    setUpAll(() {
      parser = PdfParser();
    });

    PdfOutlineNode node(String title, int? page,
        [List<PdfOutlineNode> children = const []]) {
      return PdfOutlineNode(
        title: title,
        dest: page == null ? null : PdfDest(page, PdfDestCommand.xyz, null),
        children: children,
      );
    }

    test('按大纲层级生成章节，顶层章节覆盖子章节页面', () {
      final outline = [
        node('第一章', 1, [
          node('1.1', 3),
          node('1.2', 8, [node('1.2.1', 9)]),
        ]),
        node('第二章', 15, [node('2.1', 16)]),
      ];

      final chapters = parser.chaptersFromOutline(outline, 30);

      expect(chapters.map((c) => c.title).toList(),
          ['第一章', '1.1', '1.2', '1.2.1', '第二章', '2.1']);
      expect(chapters.map((c) => c.level).toList(), [0, 1, 1, 2, 0, 1]);
      // 顶层章节索引连续，子章节标记为 -1（只做目录跳转）
      expect(chapters.map((c) => c.index).toList(), [0, -1, -1, -1, 1, -1]);

      expect(chapters[0].location.startPage, 1);
      expect(chapters[0].location.endPage, 14);
      expect(chapters[1].location.startPage, 3);
      expect(chapters[1].location.endPage, 7);
      expect(chapters[2].location.startPage, 8);
      expect(chapters[2].location.endPage, 14);
      expect(chapters[3].location.startPage, 9);
      expect(chapters[3].location.endPage, 14);
      expect(chapters[4].location.startPage, 15);
      expect(chapters[4].location.endPage, 30);
      expect(chapters[5].location.endPage, 30);
    });

    test('同层级同页码的重复书签只保留一个', () {
      final chapters = parser.chaptersFromOutline(
        [node('第一章', 5), node('第一章', 5)],
        10,
      );

      expect(chapters.length, 1);
      expect(chapters.single.location.startPage, 5);
      expect(chapters.single.location.endPage, 10);
    });

    test('无目的地的节点跳过但保留子节点并提升层级', () {
      final chapters = parser.chaptersFromOutline(
        [
          node('封面', null, [node('序言', 2)]),
        ],
        10,
      );

      expect(chapters.length, 1);
      expect(chapters.single.title, '序言');
      expect(chapters.single.level, 0);
      expect(chapters.single.index, 0);
      expect(chapters.single.location.startPage, 2);
    });

    test('忽略页码越界的书签', () {
      final chapters = parser.chaptersFromOutline(
        [node('坏书签', 0), node('坏书签2', 11)],
        10,
      );

      expect(chapters, isEmpty);
    });

    test('空大纲返回空列表', () {
      expect(parser.chaptersFromOutline(const [], 10), isEmpty);
    });
  });

  group('PdfParser.chaptersFromPageTexts', () {
    late PdfParser parser;

    setUpAll(() {
      parser = PdfParser();
    });

    test('无文本层（扫描版）整本作为一章', () {
      final chapters = parser.chaptersFromPageTexts(['', '  ', '\n']);

      expect(chapters.length, 1);
      expect(chapters.single.title, '全文');
      expect(chapters.single.location.startPage, 1);
      expect(chapters.single.location.endPage, 3);
    });

    test('单页 PDF 返回一章', () {
      final chapters = parser.chaptersFromPageTexts(['封面图片']);

      expect(chapters.length, 1);
      expect(chapters.single.location.startPage, 1);
      expect(chapters.single.location.endPage, 1);
    });

    test('按页首标题切章，页码范围严格不重叠', () {
      final chapters = parser.chaptersFromPageTexts([
        '书名\n封面',
        '第一章 开始\n正文内容',
        '正文内容',
        '第二章 继续\n正文内容',
        '正文内容',
      ]);

      expect(chapters.map((c) => c.title).toList(),
          ['书名', '第一章 开始', '第二章 继续']);
      expect(chapters[0].location.startPage, 1);
      expect(chapters[0].location.endPage, 1);
      expect(chapters[1].location.startPage, 2);
      expect(chapters[1].location.endPage, 3);
      expect(chapters[2].location.startPage, 4);
      expect(chapters[2].location.endPage, 5);

      for (var i = 0; i + 1 < chapters.length; i++) {
        expect(
          chapters[i].location.endPage! <
              chapters[i + 1].location.startPage!,
          isTrue,
          reason: '第 ${i + 1} 章与下一章页码重叠',
        );
      }
    });

    test('没有标题时整本作为一章，标题取首页首行', () {
      final chapters = parser.chaptersFromPageTexts(
          ['前言内容', '正文内容', '正文内容']);

      expect(chapters.length, 1);
      expect(chapters.single.title, '前言内容');
      expect(chapters.single.location.startPage, 1);
      expect(chapters.single.location.endPage, 3);
    });

    test('空页列表返回空章节列表', () {
      expect(parser.chaptersFromPageTexts(const []), isEmpty);
    });
  });
}
