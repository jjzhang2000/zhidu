import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:pdfrx/pdfrx.dart';
import 'package:image/image.dart' as img;

import '../../models/chapter.dart';
import '../../models/reader_typography.dart';
import 'book_format_parser.dart';
import 'rendered_content.dart';
import '../log_service.dart';
import '../storage_config.dart';

/// PDF 格式解析器
///
/// 章节检测：优先读取 PDF 书签大纲（outline），无大纲时逐页匹配章节标题正则；
/// 整本无文本层（扫描版）按单章「全文」处理。
/// 封面提取：渲染第一页为 600px 宽 PNG 图片。
class PdfParser implements BookFormatParser {
  final LogService _log = LogService();

  /// 章节标题正则（只在页首若干行匹配，避免正文中的「第一章」误判）
  static final List<RegExp> _headingPatterns = [
    RegExp(r'^第[一二三四五六七八九十百零]+章'),
    RegExp(r'^第\d+章'),
    RegExp(r'^Chapter\s+\d+', caseSensitive: false),
    RegExp(r'^\d+\.\s+[A-Za-z]'),
    RegExp(r'^[A-Z][a-z]+\s+\d+'),
  ];

  /// 扫描版检测的采样页数（在全书范围内均匀取样，避免逐页读取）
  static const int _scannedSamplePages = 8;

  /// 扫描版检测的平均每页字符数阈值：低于该值视为无有效文本层
  static const int _scannedAvgCharsThreshold = 10;

  @override
  Future<BookMetadata?> parseMetadata(String filePath, String bookId) async {
    try {
      final document = await PdfDocument.openFile(filePath);
      try {
        final title = bookTitleFromFilePath(filePath);

        final chapters = await _readChapters(document);
        _log.d('PdfParser', '检测到 ${chapters.length} 个章节');

        final String? coverPath = await _extractCover(document, bookId);

        return BookMetadata(
          title: title,
          author: '未知作者',
          totalChapters: chapters.length,
          coverPath: coverPath,
        );
      } finally {
        await document.dispose();
      }
    } catch (e, stackTrace) {
      _log.e('PdfParser', '解析 PDF 元数据失败', e, stackTrace);
      return null;
    }
  }

  @override
  Future<BookMetadata?> extractBasicMetadata(String filePath, String bookId) async {
    try {
      final document = await PdfDocument.openFile(filePath);
      try {
        final title = bookTitleFromFilePath(filePath);

        // 只渲染封面，跳过逐页文本提取（章节检测在打开书籍时懒加载）
        final coverPath = await _extractCover(document, bookId);

        return BookMetadata(
          title: title,
          author: '未知作者',
          totalChapters: 0,
          coverPath: coverPath,
        );
      } finally {
        await document.dispose();
      }
    } catch (e, stackTrace) {
      _log.e('PdfParser', '轻量提取基本信息失败', e, stackTrace);
      return null;
    }
  }

  @override
  Future<List<Chapter>> getChapters(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      _log.w('PdfParser', '文件不存在: $filePath');
      return [];
    }

    try {
      final document = await PdfDocument.openFile(filePath);
      try {
        return await _readChapters(document);
      } finally {
        await document.dispose();
      }
    } catch (e, stackTrace) {
      _log.e('PdfParser', '获取章节列表失败', e, stackTrace);
      return [];
    }
  }

  /// 提取章节内容：按 startPage-endPage 范围提取页面文本，转换为 <p> 包裹的 HTML
  @override
  Future<Chapter> getChapterContent(
      String filePath, Chapter chapter) async {
    final file = File(filePath);
    if (!await file.exists()) {
      _log.w('PdfParser', '文件不存在: $filePath');
      throw Exception('PDF file not found: $filePath');
    }

    try {
      final document = await PdfDocument.openFile(filePath);
      final buffer = StringBuffer();
      try {
        final startPage = chapter.location.startPage;
        final endPage = chapter.location.endPage;

        if (startPage == null || endPage == null) {
          _log.w('PdfParser', '章节缺少页面范围信息: ${chapter.title}');
          return chapter;
        }

        for (int pageNum = startPage;
            pageNum <= endPage && pageNum <= document.pages.length;
            pageNum++) {
          final page = document.pages[pageNum - 1];
          final pageText = await page.loadText();

          if (buffer.isNotEmpty) {
            buffer.write('\n\n');
          }
          buffer.write(pageText?.fullText ?? '');
        }
      } finally {
        await document.dispose();
      }

      final plainText = buffer.toString().trim();

      if (plainText.isEmpty) {
        _log.w('PdfParser', '章节内容为空: ${chapter.title}');
        return chapter;
      }

      final paragraphs =
          plainText.split('\n').where((p) => p.trim().isNotEmpty);
      final htmlContent =
          paragraphs.map((p) => '<p>${p.trim()}</p>').join('\n');

      return Chapter(
        bookId: chapter.bookId,
        index: chapter.index,
        title: chapter.title,
        location: chapter.location,
        level: chapter.level,
        htmlContent: htmlContent,
      );
    } catch (e, stackTrace) {
      _log.e('PdfParser', '获取章节内容失败', e, stackTrace);
      return chapter;
    }
  }

  /// 获取顶层章节的完整内容
  ///
  /// PDF 顶层章节的页码范围已覆盖其子章节（结束页到下一个同级/更高级书签前），
  /// 因此直接返回该章节内容即可。
  @override
  Future<RenderedContent?> getChapterContentMerged(
      String filePath, Chapter chapter, List<Chapter> allChapters) async {
    final c = await getChapterContent(filePath, chapter);
    final html = c.htmlContent;
    if (html == null || html.isEmpty) return null;
    return RenderedContent(html);
  }

  /// PDF 无独立开头 HTML，调用方按页码从第 1 页开始
  @override
  Future<RenderedContent?> getOpeningContent(String filePath) async {
    return null;
  }

  /// PDF 无 HTML 锚点，直接返回 null
  @override
  Future<String?> getAnchorText(
          String filePath, String chapterHref, String anchorId) async =>
      null;

  /// PDF 无原始排版信息（固定版式），返回 null 由阅读页使用应用默认值
  @override
  Future<ReaderTypography?> getReaderTypography(String filePath) async {
    return null;
  }

  /// 判断 PDF 是否为扫描版：均匀采样若干页，按平均每页字符数判定
  ///
  /// 扫描件每页几乎抽不到文字（接近 0），文字版每页有几百上千字符，
  /// 两者差距极大，用很低的阈值即可稳定区分。检测失败返回 null。
  @override
  Future<bool?> detectIsScanned(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      _log.w('PdfParser', '文件不存在: $filePath');
      return null;
    }

    try {
      final document = await PdfDocument.openFile(filePath);
      try {
        final indexes = scannedSampleIndexes(document.pages.length);
        final pageTexts = <String>[];
        for (final index in indexes) {
          final text = await document.pages[index].loadText();
          pageTexts.add(text?.fullText ?? '');
        }
        final scanned = isScannedFromPageTexts(pageTexts);
        _log.d('PdfParser', '扫描版检测: $scanned (采样 ${pageTexts.length} 页)');
        return scanned;
      } finally {
        await document.dispose();
      }
    } catch (e, stackTrace) {
      _log.e('PdfParser', '扫描版检测失败', e, stackTrace);
      return null;
    }
  }

  /// 计算扫描版检测的采样页下标（0 基）：页数不超过采样数时全取，
  /// 否则在全书范围内均匀取样
  @visibleForTesting
  List<int> scannedSampleIndexes(int totalPages) {
    if (totalPages <= _scannedSamplePages) {
      return List<int>.generate(totalPages, (i) => i);
    }
    final step = totalPages / _scannedSamplePages;
    return List<int>.generate(
        _scannedSamplePages, (i) => (i * step).floor());
  }

  /// 按采样页文本判断是否扫描版（纯逻辑，便于单测）
  ///
  /// 平均每页非空白字符数低于阈值视为扫描版；无采样页时不判定为扫描版。
  @visibleForTesting
  bool isScannedFromPageTexts(List<String> pageTexts) {
    if (pageTexts.isEmpty) return false;
    var totalChars = 0;
    for (final text in pageTexts) {
      totalChars += text.replaceAll(RegExp(r'\s'), '').length;
    }
    return totalChars / pageTexts.length < _scannedAvgCharsThreshold;
  }

  /// 读取章节结构：书签大纲优先，无大纲时退回逐页文本探测
  Future<List<Chapter>> _readChapters(PdfDocument document) async {
    final totalPages = document.pages.length;
    if (totalPages == 0) return [];

    final outline = await document.loadOutline();
    if (outline.isNotEmpty) {
      final chapters = chaptersFromOutline(outline, totalPages);
      if (chapters.isNotEmpty) {
        _log.d('PdfParser', '按书签大纲解析到 ${chapters.length} 个章节');
        return chapters;
      }
    }

    return _detectChaptersFromText(document, totalPages);
  }

  /// 书签大纲 → 章节列表（纯逻辑，便于单测）
  ///
  /// 顶层章节覆盖到下一个顶层章节之前，保证阅读连续、缩写覆盖整章；
  /// 子章节只作为目录跳转入口。无有效目的地的节点跳过，但保留其子节点
  /// （子节点层级提升），避免整段书签丢失。
  @visibleForTesting
  List<Chapter> chaptersFromOutline(
      List<PdfOutlineNode> outline, int totalPages) {
    final entries = <_OutlineEntry>[];

    void walk(List<PdfOutlineNode> nodes, int level) {
      for (final node in nodes) {
        final title = node.title.trim();
        final page = node.dest?.pageNumber;
        final hasPage = page != null && page >= 1 && page <= totalPages;
        if (hasPage && title.isNotEmpty) {
          entries.add(_OutlineEntry(title, page, level));
        }
        walk(node.children, hasPage ? level + 1 : level);
      }
    }

    walk(outline, 0);
    if (entries.isEmpty) return [];

    // 顶级节点都没有目的地时，把最浅层提升为 level 0
    var minLevel = entries.first.level;
    for (final entry in entries) {
      if (entry.level < minLevel) minLevel = entry.level;
    }
    if (minLevel > 0) {
      for (final entry in entries) {
        entry.level -= minLevel;
      }
    }

    // 去除同层级同页码的重复书签
    final unique = <_OutlineEntry>[];
    for (final entry in entries) {
      if (unique.isNotEmpty) {
        final prev = unique.last;
        if (prev.level == entry.level && prev.page == entry.page) continue;
      }
      unique.add(entry);
    }

    final chapters = <Chapter>[];
    var topLevelIndex = 0;
    for (var i = 0; i < unique.length; i++) {
      final entry = unique[i];
      // 结束页 = 下一个「页码更大且层级不深于当前节点」的书签之前
      var endPage = totalPages;
      for (var j = i + 1; j < unique.length; j++) {
        final next = unique[j];
        if (next.page >= entry.page && next.level <= entry.level) {
          endPage = next.page - 1;
          break;
        }
      }
      if (endPage < entry.page) endPage = entry.page;

      chapters.add(Chapter(
        index: entry.level == 0 ? topLevelIndex++ : -1,
        title: entry.title,
        level: entry.level,
        location: ChapterLocation(
          startPage: entry.page,
          endPage: endPage,
        ),
      ));
    }
    return chapters;
  }

  /// 无大纲时逐页探测章节标题（逐页取文本后交给纯逻辑处理）
  Future<List<Chapter>> _detectChaptersFromText(
      PdfDocument document, int totalPages) async {
    final pageContents = <String>[];
    for (var i = 0; i < totalPages; i++) {
      final page = document.pages[i];
      final text = await page.loadText();
      pageContents.add(text?.fullText ?? '');
    }
    return chaptersFromPageTexts(pageContents);
  }

  /// 逐页文本 → 章节列表（纯逻辑，便于单测）
  ///
  /// 页码范围严格不重叠：章节结束页 = 下一个标题页 - 1；
  /// 整本无文本层（扫描版）时整本作为一章，不做封面跳过。
  @visibleForTesting
  List<Chapter> chaptersFromPageTexts(List<String> pageContents) {
    final totalPages = pageContents.length;
    if (totalPages == 0) return [];

    // 无文本层（扫描版）：页面仍以图像渲染，整本作为一章即可
    if (pageContents.every((text) => text.trim().isEmpty)) {
      _log.d('PdfParser', '未检测到文本层，整本作为一章');
      return [
        Chapter(
          index: 0,
          title: '全文',
          location: ChapterLocation(startPage: 1, endPage: totalPages),
        ),
      ];
    }

    final boundaries = <int>[]; // 标题所在页的 0 基下标
    final titles = <String>[];
    for (var i = 0; i < totalPages; i++) {
      final lines = pageContents[i]
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .take(6);
      for (final line in lines) {
        if (_headingPatterns.any((pattern) => pattern.hasMatch(line))) {
          if (boundaries.isEmpty || i > boundaries.last) {
            boundaries.add(i);
            titles.add(line.length > 60 ? '${line.substring(0, 60)}…' : line);
          }
          break;
        }
      }
    }

    if (boundaries.isEmpty) {
      return [
        Chapter(
          index: 0,
          title: _pageTitle(pageContents.first, fallback: '全文'),
          location: ChapterLocation(startPage: 1, endPage: totalPages),
        ),
      ];
    }

    // 第一个标题之前的内容（封面/目录/前言）作为独立章节保留
    if (boundaries.first > 0) {
      boundaries.insert(0, 0);
      titles.insert(0, _pageTitle(pageContents.first, fallback: '封面'));
    }

    final chapters = <Chapter>[];
    for (var i = 0; i < boundaries.length; i++) {
      final startPage = boundaries[i] + 1;
      final endPage =
          i + 1 < boundaries.length ? boundaries[i + 1] : totalPages;
      chapters.add(Chapter(
        index: i,
        title: titles[i],
        location: ChapterLocation(startPage: startPage, endPage: endPage),
      ));
    }
    _log.d('PdfParser', '文本探测到 ${chapters.length} 个章节');
    return chapters;
  }

  /// 取页面第一行非空文本作为标题（封面 / 无标题章节兜底）
  String _pageTitle(String text, {required String fallback}) {
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) {
        return trimmed.length > 30 ? '${trimmed.substring(0, 30)}…' : trimmed;
      }
    }
    return fallback;
  }

  /// 提取 PDF 封面（渲染第一页为图片）
  Future<String?> _extractCover(PdfDocument document, String bookId) async {
    try {
      if (document.pages.isEmpty) {
        _log.w('PdfParser', 'PDF没有页面');
        return null;
      }

      final firstPage = document.pages[0];

      final pageWidth = firstPage.width;
      final pageHeight = firstPage.height;
      final targetWidth = 600;
      final targetHeight = (pageHeight * targetWidth / pageWidth).round();

      final pdfImage = await firstPage.render(
        width: targetWidth,
        height: targetHeight,
        backgroundColor: 0xFFFFFFFF,
      );

      if (pdfImage == null) {
        _log.w('PdfParser', '渲染返回空图片');
        return null;
      }

      final image = img.Image(width: targetWidth, height: targetHeight);

      final pixels = pdfImage.pixels;

      for (int y = 0; y < targetHeight; y++) {
        for (int x = 0; x < targetWidth; x++) {
          final offset = (y * pdfImage.width + x) * 4;
          if (offset + 3 < pixels.length) {
            final r = pixels[offset];
            final g = pixels[offset + 1];
            final b = pixels[offset + 2];
            final a = pixels[offset + 3];
            image.setPixelRgba(x, y, r, g, b, a);
          }
        }
      }

      final pngBytes = Uint8List.fromList(img.encodePng(image));

      final coverPath =
          await StorageConfig.saveCover(bookId, pngBytes, 'png');

      pdfImage.dispose();

      return coverPath;
    } catch (e, stackTrace) {
      _log.e('PdfParser', '提取封面渲染失败', e, stackTrace);
      return null;
    }
  }
}

/// 书签大纲条目（解析过程中的临时结构）
class _OutlineEntry {
  final String title;
  final int page;
  int level;

  _OutlineEntry(this.title, this.page, this.level);
}
