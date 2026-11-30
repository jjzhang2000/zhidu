import 'package:path/path.dart' as p;

import '../../models/chapter.dart';
import '../../models/reader_typography.dart';
import 'rendered_content.dart';

/// 由文件路径推导书籍标题：去掉扩展名，把下划线/连字符换成空格
String bookTitleFromFilePath(String filePath) => p
    .basenameWithoutExtension(filePath)
    .replaceAll('_', ' ')
    .replaceAll('-', ' ');

/// 书籍元数据解析结果（parseMetadata 返回值）
///
/// 仅包含导入时需要的轻量信息，不包含章节内容。
class BookMetadata {
  final String title;
  final String author;
  final int totalChapters;
  final String? coverPath;
  final String? language;
  final String? publisher;
  final String? publishDate;

  BookMetadata({
    required this.title,
    required this.author,
    required this.totalChapters,
    this.coverPath,
    this.language,
    this.publisher,
    this.publishDate,
  });
}

/// 书籍格式解析器抽象接口（策略模式）
///
/// 实现类：EpubParser / PdfParser
/// 调用方：FormatRegistry、BookService（parseMetadata）、BookScreen、ChapterScreen、SummaryService（getChapters/getChapterContent）
abstract class BookFormatParser {
  /// 解析书籍元数据（导入/打开书籍时）
  ///
  /// 提取标题、作者、封面、章节数等基本信息，不读取章节正文。
  ///
  /// [filePath] 文件本地路径
  /// [bookId] 书籍唯一标识符（用于封面保存路径）
  /// 返回 [BookMetadata]，解析失败返回 null
  Future<BookMetadata?> parseMetadata(String filePath, String bookId);

  /// 轻量提取书籍基本信息（批量导入阶段）
  ///
  /// 只读书名、作者、封面三项，不解析章节结构与正文内容，
  /// 以降低批量导入时的 I/O 与 CPU 压力。
  Future<BookMetadata?> extractBasicMetadata(String filePath, String bookId);

  /// 获取所有章节列表（含 index、title、location、level）
  Future<List<Chapter>> getChapters(String filePath);

  /// 获取指定章节的完整 HTML 内容
  Future<Chapter> getChapterContent(String filePath, Chapter chapter);

  /// 获取顶层章节的完整内容（包含其下所有子章节，以第一级章节为边界）
  ///
  /// EPUB 等多级目录格式需覆盖此方法，将顶层章节（level==0）与其后连续的
  /// 子章节合并为一段完整内容；PDF 按页码范围组织，顶层章节的范围已覆盖子章节，
  /// 直接返回该章节内容即可。
  Future<RenderedContent?> getChapterContentMerged(
      String filePath, Chapter chapter, List<Chapter> allChapters);

  /// 获取书籍原始排版（字号/行距/段距）
  ///
  /// 读取书籍自身 CSS 中定义的正文排版，用于阅读页排版的起步值与「重置」目标。
  /// 无排版信息的格式（如 PDF）返回 null，由调用方使用应用默认值。
  Future<ReaderTypography?> getReaderTypography(String filePath) async => null;

  /// 获取书籍开头（前置页）的 HTML 内容
  ///
  /// 用于「阅读」按钮从书籍开头开始阅读。EPUB 合并首个 spine 文档到第一个
  /// 顶层章节之前的所有文档（封面/版权页/目录等）；没有前置页时（包括 PDF
  /// 这类按页码阅读的格式）返回 null，由调用方从第一章 / 第 1 页开始。
  Future<RenderedContent?> getOpeningContent(String filePath);

  /// 判断书籍是否为扫描版（无有效文本层）
  ///
  /// 依据页面可抽取的文字量判断：扫描件每页几乎抽不到文字，文字版每页有
  /// 几百上千字符。仅对 PDF 等按页渲染的格式有意义，文本格式（EPUB）返回
  /// null 表示不适用；返回 null 也表示检测失败，调用方不做缓存。
  Future<bool?> detectIsScanned(String filePath) async => null;

  /// 读取章节文件中指定 id 锚点元素的可见文本
  ///
  /// 用于「链接指向 `文件#锚点`」时定位到锚点所在位置：分页渲染会丢弃元素 id，
  /// 只能在源文件中取该 id 元素的文本，再按文本在渲染结果中定位。
  /// 不支持锚点的格式（如 PDF）返回 null。
  Future<String?> getAnchorText(
          String filePath, String chapterHref, String anchorId) async =>
      null;
}

/// 文件格式解析器注册表（注册表模式）
///
/// 扩展名 → 解析器映射，新增格式只需注册新解析器，无需修改现有代码。
/// 在 main.dart 中调用 [register]，运行时通过 [getParser] 获取解析器。
class FormatRegistry {
  /// 扩展名（小写）→ 解析器实例
  static final Map<String, BookFormatParser> _parsers = {};

  /// 注册解析器，同名扩展名会被覆盖
  static void register(String extension, BookFormatParser parser) {
    _parsers[extension.toLowerCase()] = parser;
  }

  /// 获取解析器，未注册时返回 null，查找不区分大小写
  static BookFormatParser? getParser(String extension) {
    return _parsers[extension.toLowerCase()];
  }

  /// 检查指定格式是否已注册
  static bool isSupported(String extension) {
    return _parsers.containsKey(extension.toLowerCase());
  }

  /// 获取所有已注册的格式扩展名列表
  static List<String> getSupportedFormats() {
    return _parsers.keys.toList();
  }

  /// 清空所有解析器（主要用于测试）
  static void clear() {
    _parsers.clear();
  }
}
