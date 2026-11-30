// 扫描版 PDF 的逐页 OCR 服务：页面渲染为图片 → 看图模型识别文字 → 按页缓存

import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';

import 'ai_service.dart';
import 'file_storage_service.dart';
import 'log_service.dart';
import 'storage_config.dart';

/// OCR 进度（done/total 为整本页数维度，currentPage 为当前识别页）
class PdfOcrProgress {
  final int done;
  final int total;
  final int currentPage;

  const PdfOcrProgress({
    required this.done,
    required this.total,
    required this.currentPage,
  });

  /// 完成比例（0.0-1.0）
  double get ratio => total <= 0 ? 0 : done / total;
}

/// 扫描版 PDF 的逐页 OCR 服务（单例）
///
/// 把 PDF 页面渲染为图片交给具备看图能力的 AI 识别文字，识别结果按页缓存到
/// `books/{bookId}/ocr/page-XXXX.txt`。缩写与译文复用同一份页面文本缓存，
/// 已识别的页面不会重复调用 AI。
class PdfOcrService {
  static final PdfOcrService _instance = PdfOcrService._internal();

  factory PdfOcrService() => _instance;

  PdfOcrService._internal();

  final _ai = AIService();
  final _log = LogService();
  final _fileStorage = FileStorageService();

  /// 当前 AI 是否可执行 OCR（已配置且配置保存的探测结论为支持看图）
  bool get isAvailable => _ai.supportsVision;

  /// 读取已缓存的页面文字；未缓存返回 null，缓存为空页返回空串
  Future<String?> readCachedPageText(String bookId, int pageNumber) async {
    final path = await StorageConfig.getOcrPagePath(bookId, pageNumber);
    if (!await File(path).exists()) return null;
    final text = await _fileStorage.readText(path);
    return text?.trim() ?? '';
  }

  /// 读取指定页码范围已缓存的文字并按页拼接
  Future<String> chapterText(String bookId, int startPage, int endPage) async {
    final buffer = StringBuffer();
    for (var page = startPage; page <= endPage; page++) {
      final text = await readCachedPageText(bookId, page);
      if (text == null || text.isEmpty) continue;
      if (buffer.isNotEmpty) buffer.write('\n\n');
      buffer.write(text);
    }
    return buffer.toString().trim();
  }

  /// 识别指定书籍页面（整本维度）：优先识别 [priorityStart]-[priorityEnd]，
  /// 再处理其余页面；已缓存的页面直接跳过（计入进度）。
  ///
  /// [onProgress] 每处理完一页回调一次（用于界面进度提示）；
  /// [isCancelled] 返回 true 时尽快停止（用户离开阅读页等场景）。
  Future<void> ensureBookOcr({
    required String bookId,
    required String filePath,
    required int priorityStart,
    required int priorityEnd,
    void Function(PdfOcrProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (!isAvailable) return;

    final file = File(filePath);
    if (!await file.exists()) {
      _log.w('PdfOcrService', 'PDF 文件不存在: $filePath');
      return;
    }

    PdfDocument? document;
    try {
      document = await PdfDocument.openFile(filePath);
      final total = document.pages.length;
      if (total == 0) return;

      final order = _pageOrder(total, priorityStart, priorityEnd);
      var done = 0;
      for (final pageNumber in order) {
        if (isCancelled?.call() ?? false) return;

        final path = await StorageConfig.getOcrPagePath(bookId, pageNumber);
        if (!await File(path).exists()) {
          final text = await _ocrPage(document, pageNumber);
          if (text != null) {
            await _fileStorage.writeText(path, text);
          }
        }

        done++;
        onProgress?.call(PdfOcrProgress(
          done: done,
          total: total,
          currentPage: pageNumber,
        ));
      }
    } catch (e, stackTrace) {
      _log.e('PdfOcrService', 'OCR 识别失败: $filePath', e, stackTrace);
    } finally {
      await document?.dispose();
    }
  }

  /// 页面处理顺序：优先当前章节页码范围，再按页码顺序处理其余页面
  List<int> _pageOrder(int totalPages, int priorityStart, int priorityEnd) {
    final low = priorityStart.clamp(1, totalPages);
    final high = priorityEnd.clamp(1, totalPages);
    final order = <int>[];
    for (var page = low; page <= high; page++) {
      order.add(page);
    }
    for (var page = 1; page <= totalPages; page++) {
      if (page < low || page > high) order.add(page);
    }
    return order;
  }

  /// 识别单页文字：页面已有文本层时直接复用，否则渲染为图片走视觉识别
  Future<String?> _ocrPage(PdfDocument document, int pageNumber) async {
    final page = document.pages[pageNumber - 1];

    final textLayer = (await page.loadText())?.fullText.trim() ?? '';
    if (textLayer.length >= 20) return textLayer;

    final pngBytes = await _renderPagePng(page);
    if (pngBytes == null) return null;
    return await _ai.ocrImage(pngBytes);
  }

  /// 把 PDF 页面渲染为 PNG（宽 1600px，等比高度）
  Future<Uint8List?> _renderPagePng(PdfPage page) async {
    const targetWidth = 1600;
    final targetHeight = (page.height * targetWidth / page.width).round();

    final pdfImage = await page.render(
      width: targetWidth,
      height: targetHeight,
      backgroundColor: 0xFFFFFFFF,
    );
    if (pdfImage == null) return null;

    final image = img.Image(width: pdfImage.width, height: pdfImage.height);
    final pixels = pdfImage.pixels;
    for (var y = 0; y < pdfImage.height; y++) {
      for (var x = 0; x < pdfImage.width; x++) {
        final offset = (y * pdfImage.width + x) * 4;
        if (offset + 3 < pixels.length) {
          image.setPixelRgba(
            x,
            y,
            pixels[offset],
            pixels[offset + 1],
            pixels[offset + 2],
            pixels[offset + 3],
          );
        }
      }
    }
    pdfImage.dispose();
    return Uint8List.fromList(img.encodePng(image));
  }
}
