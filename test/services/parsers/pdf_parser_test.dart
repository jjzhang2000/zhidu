import 'package:flutter_test/flutter_test.dart';
import 'package:zhidu/models/chapter.dart';
import 'package:zhidu/services/parsers/pdf_parser.dart';

void main() {
  group('PdfParser', () {
    late PdfParser parser;
    late String nonExistentPath;

    setUpAll(() {
      parser = PdfParser();
      nonExistentPath = '/non/existent/path/book.pdf';
    });

    group('getChapters', () {
      test('returns empty list when file does not exist', () async {
        final chapters = await parser.getChapters(nonExistentPath);
        expect(chapters, isEmpty);
      });
    });

    group('getChapterContent', () {
      test('throws Exception when file does not exist', () async {
        final chapter = Chapter(
          bookId: 'test',
          index: 0,
          title: 'Test Chapter',
          location: ChapterLocation(startPage: 1, endPage: 10),
        );

        expect(
          () => parser.getChapterContent(nonExistentPath, chapter),
          throwsA(isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('PDF file not found'),
          )),
        );
      });
    });

    group('ChapterLocation', () {
      test('ChapterLocation with null pages', () {
        final location = ChapterLocation();
        expect(location.href, isNull);
        expect(location.startPage, isNull);
        expect(location.endPage, isNull);
      });

      test('ChapterLocation with href', () {
        final location = ChapterLocation(href: 'chapter1.xhtml');
        expect(location.href, equals('chapter1.xhtml'));
        expect(location.startPage, isNull);
        expect(location.endPage, isNull);
      });

      test('ChapterLocation with page range', () {
        final location = ChapterLocation(startPage: 1, endPage: 10);
        expect(location.href, isNull);
        expect(location.startPage, equals(1));
        expect(location.endPage, equals(10));
      });
    });

    group('扫描版检测', () {
      test('每页几乎无文字判定为扫描版', () {
        final scanned = parser.isScannedFromPageTexts(
          ['', '  \n ', '    ', ''],
        );
        expect(scanned, isTrue);
      });

      test('每页有大量文字判定为文字版', () {
        final text = '这是一个正常文字版 PDF 的页面文本内容。' * 20;
        expect(parser.isScannedFromPageTexts([text, text, text]), isFalse);
      });

      test('无采样页时不判定为扫描版', () {
        expect(parser.isScannedFromPageTexts([]), isFalse);
      });

      test('采样页数不超过上限时全取', () {
        expect(parser.scannedSampleIndexes(5), [0, 1, 2, 3, 4]);
      });

      test('采样页数超过上限时均匀取样且不重复', () {
        final indexes = parser.scannedSampleIndexes(100);
        expect(indexes.length, 8);
        expect(indexes.toSet().length, indexes.length);
        expect(indexes.every((i) => i >= 0 && i < 100), isTrue);
        expect(indexes, orderedEquals(List.of(indexes)..sort()));
      });
    });
  });
}
