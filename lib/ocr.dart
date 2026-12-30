import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

/// الأرقام العربية الهندية والفارسية اللي بتتكتب على الفلوس واليفطات
const _indic = '٠١٢٣٤٥٦٧٨٩';
const _persian = '۰۱۲۳۴۵۶۷۸۹';

/// بيحوّل أي أرقام شرقية لأرقام عادية، عشان المقارنة والكلام
String fixDigits(String text) {
  final out = StringBuffer();
  for (final rune in text.runes) {
    final c = String.fromCharCode(rune);
    final i = _indic.indexOf(c);
    final j = _persian.indexOf(c);
    if (i >= 0) {
      out.write(i);
    } else if (j >= 0) {
      out.write(j);
    } else {
      out.write(c);
    }
  }
  return out.toString();
}

/// تنقية أسطر Tesseract العربية من شوشرة النقط والرموز العشوائية
List<String> cleanArabicLines(String raw) {
  final out = <String>[];
  final hasArabic = RegExp(r'[\u0600-\u06FF]');
  final hasDigitOrLetter = RegExp(r'[\u0600-\u06FFa-zA-Z0-9\u0660-\u0669]');
  for (final line in raw.split('\n')) {
    final cleaned = line.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.isEmpty) continue;
    // نتجاهل الأسطر اللي كلها رموز أو نقطة واحدة بدون أي حرف حقيقي
    if (!hasDigitOrLetter.hasMatch(cleaned)) continue;
    if (cleaned.length < 2 && !hasArabic.hasMatch(cleaned) && !RegExp(r'[0-9\u0660-\u0669]').hasMatch(cleaned)) {
      continue;
    }
    if (!out.contains(cleaned)) out.add(cleaned);
  }
  return out;
}

/// سطر مقروء، وارتفاعه بالبكسل (بنقرا الأكبر الأول في اليفطات)
class TextLine {
  TextLine(this.text, this.height, this.box);
  final String text;
  final double height;
  final Rect box;
}

class Read {
  Read({required this.latin, required this.arabic, required this.lines});
  final String latin;
  final String arabic;
  final List<TextLine> lines;

  static final empty = Read(latin: '', arabic: '', lines: const []);

  /// الأسطر العربية المنقّاة (إن وجدت)
  List<String> get arabicLines => cleanArabicLines(arabic);

  /// هل النص المقروء فيه عربي فعلي؟
  bool get hasArabic => arabicLines.any((l) => RegExp(r'[\u0600-\u06FF]').hasMatch(l));

  /// كل الكلام اللي اتقرا، عربي وأرقام ولاتيني، من غير تكرار
  String get all {
    final parts = <String>[];
    for (final line in arabicLines) {
      if (!parts.contains(line)) parts.add(line);
    }
    for (final line in lines) {
      final t = line.text.trim();
      if (t.isNotEmpty && !parts.contains(t)) parts.add(t);
    }
    if (parts.isEmpty) {
      for (final line in latin.split('\n')) {
        final t = line.trim();
        if (t.isNotEmpty && !parts.contains(t)) parts.add(t);
      }
    }
    return parts.join('، ');
  }

  /// نص القراءة الصوتية الذكي:
  /// لا نرمي العربي أبداً لو ML Kit لقى رقم أو حرف لاتيني صغير!
  /// لو فيه عربي نقراه كله (أول أسطر مفيدة)، ولو فيه أرقام أو كلمات لاتينية مش مكررة نضيفها.
  String spokenText({int maxLatinLines = 3, int maxArabicLines = 12}) {
    final ar = arabicLines.take(maxArabicLines).toList();
    if (ar.isNotEmpty) {
      final combined = <String>[...ar];
      final arNorm = ar.join(' ').replaceAll(RegExp(r'\s+'), '');
      for (final line in lines.take(maxLatinLines)) {
        final t = line.text.trim();
        if (t.length < 2) continue;
        // لو السطر مجرد شوشرة قصيرة أو أرقام/حروف موجودة بالفعل جوه العربي نتجاهله
        if (arNorm.contains(t.replaceAll(RegExp(r'\s+'), ''))) continue;
        if (!combined.contains(t)) combined.add(t);
      }
      return combined.join('. ');
    }
    final top = lines.take(maxLatinLines).map((l) => l.text.trim()).where((t) => t.isNotEmpty).toList();
    return top.isNotEmpty ? top.join('. ') : all;
  }

  bool get any => all.isNotEmpty;
}

/// قراءة الكلام من صورة: ML Kit للحروف اللاتينية والأرقام، وتيسراكت للعربي.
/// الاتنين على الجهاز، مفيش نت.
class Ocr {
  TextRecognizer? _latin;
  bool _arabicWarned = false;

  /// سبب تعطّل حاجة، عشان يتقال مرة واحدة بدل السكوت
  String? problem;

  Future<Read> _run(InputImage image, {required bool arabic, String? path}) async {
    problem = null;
    final errors = <String>[];
    final lines = <TextLine>[];
    var latin = '';
    try {
      final engine = _latin ??= TextRecognizer(script: TextRecognitionScript.latin);
      final result = await engine.processImage(image);
      latin = result.text;
      for (final block in result.blocks) {
        for (final line in block.lines) {
          final box = line.boundingBox;
          final text = line.text.trim();
          if (text.isNotEmpty) lines.add(TextLine(text, box.height.toDouble(), box));
        }
      }
    } catch (e) {
      errors.add('قارئ الأرقام والحروف مش شغال: $e');
    }
    var arabicText = '';
    if (arabic && path != null) {
      try {
        arabicText = await TesseractOcr.extractText(
          path,
          config: OCRConfig(language: 'ara', engine: OCREngine.tesseract),
        );
      } catch (e) {
        // ملف اللغة العربي مش متحزم أو التحميل فشل: نقول مرة واحدة
        if (!_arabicWarned) {
          _arabicWarned = true;
          errors.add('قارئ العربي مش شغال على الجهاز');
        }
      }
    }
    if (errors.isNotEmpty) problem = errors.join('. ');
    // الأكبر الأول: في اليفطة الاسم الكبير هو المهم
    lines.sort((a, b) => b.height.compareTo(a.height));
    return Read(latin: latin, arabic: arabicText, lines: lines);
  }

  /// من صورة على القرص (أحسن حاجة للعربي: تيسراكت بيقرا ملف)
  Future<Read> file(String path, {bool arabic = true}) =>
      _run(InputImage.fromFilePath(path), arabic: arabic, path: path);

  /// من فريم كاميرا NV21، من غير ملف ولا ترميز (أسرع، للأرقام)
  Future<Read> frame(
    Uint8List bytes,
    int width,
    int height,
    int rotation, {
    bool arabic = false,
    int? bytesPerRow,
  }) =>
      _run(
        InputImage.fromBytes(
          bytes: bytes,
          metadata: InputImageMetadata(
            size: Size(width.toDouble(), height.toDouble()),
            rotation: switch (((rotation % 360) + 360) % 360) {
              90 => InputImageRotation.rotation90deg,
              180 => InputImageRotation.rotation180deg,
              270 => InputImageRotation.rotation270deg,
              _ => InputImageRotation.rotation0deg,
            },
            format: InputImageFormat.nv21,
            bytesPerRow: (bytesPerRow != null && bytesPerRow >= width) ? bytesPerRow : width,
          ),
        ),
        arabic: arabic,
      );

  Future<void> close() async {
    await _latin?.close();
    _latin = null;
  }
}
