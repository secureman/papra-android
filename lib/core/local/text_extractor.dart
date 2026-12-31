import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

/// Pulls searchable text out of a stored file.
typedef TextExtractor = Future<String> Function(String path, String mimeType);

const _ocrConfig = OCRConfig(language: 'ara+fra+eng');

/// The page (1-based) and page count of the PDF being read.
final ocrPage = ValueNotifier<(int, int)?>(null);

/// A PDF page with less embedded text than this is treated as a scan.
const _minTextPerPage = 20;

/// On-device extraction: text files are read, images are OCRed, and PDFs use
/// their embedded text with OCR for the scanned pages.
Future<String> extractDocumentText(String path, String mimeType) async {
  if (mimeType.startsWith('text/')) return File(path).readAsString();
  if (mimeType.startsWith('image/')) {
    return TesseractOcr.extractText(path, config: _ocrConfig);
  }
  if (mimeType == 'application/pdf') return _extractPdf(path);
  return '';
}

Future<String> _extractPdf(String path) async {
  await pdfrxFlutterInitialize();
  final document = await PdfDocument.openFile(path);
  try {
    final text = StringBuffer();
    final count = document.pages.length;
    for (final (index, page) in document.pages.indexed) {
      ocrPage.value = (index + 1, count);
      var pageText = (await page.loadText())?.fullText ?? '';
      if (pageText.trim().length < _minTextPerPage) {
        pageText = await _ocrPage(page);
      }
      text.writeln(pageText);
    }
    return text.toString().trim();
  } finally {
    ocrPage.value = null;
    await document.dispose();
  }
}

Future<String> _ocrPage(PdfPage page) async {
  // About 200 dpi, capped so huge pages don't exhaust memory.
  final scale = min(200 / 72, 2500 / max(page.width, page.height));
  final width = (page.width * scale).round();
  final height = (page.height * scale).round();
  final image = await page.render(
    width: width,
    height: height,
    fullWidth: width.toDouble(),
    fullHeight: height.toDouble(),
  );
  if (image == null) return '';
  final decoded = Completer<ui.Image>();
  try {
    ui.decodeImageFromPixels(
      image.pixels,
      image.width,
      image.height,
      ui.PixelFormat.bgra8888,
      decoded.complete,
    );
    final bitmap = await decoded.future;
    final png = await bitmap.toByteData(format: ui.ImageByteFormat.png);
    bitmap.dispose();
    if (png == null) return '';
    final temp = File('${(await getTemporaryDirectory()).path}/ocr_page.png');
    await temp.writeAsBytes(png.buffer.asUint8List(), flush: true);
    try {
      return await TesseractOcr.extractText(temp.path, config: _ocrConfig);
    } finally {
      await temp.delete();
    }
  } finally {
    image.dispose();
  }
}
