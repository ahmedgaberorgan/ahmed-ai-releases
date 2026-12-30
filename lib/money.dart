import 'dart:math';
import 'dart:typed_data';

import 'ocr.dart' show fixDigits;

/// نوع الورقة: ورق أو بلاستيك (بوليمر)
enum Kind { paper, polymer }

/// عيلة اللون، مش لون واحد بالظبط: الإضاءة بتغيّر الرقم
enum Family { lilac, deepViolet, navy, turquoise, palePink, mint, redBrown, blueGrey, cyanBlue, olive, orange, unknown }

/// ورقة نقدية واحدة. الأرقام من جدول CBE اللي اتأكد (ديسمبر ٢٠٢٦).
class Denom {
  const Denom(this.value, this.label, this.kind, this.family, this.widthMm, this.heightMm, this.corner,
      {this.altFamilies = const {}});
  final num value; // بالجنيه: ٠.٢٥ و٠.٥ موجودين
  final String label;
  final Kind kind;
  final Family family;

  /// عائلات لون بديلة ممكن تطلع حسب وش الورقة أو درجة الإضاءة
  final Set<Family> altFamilies;
  final int widthMm, heightMm;

  /// مكان الرقم الكبير: ١ = فوق يمين، ٢ = فوق شمال، ٣ = تحت شمال، ٤ = حد الشمال
  final int corner;

  double get ratio => widthMm / heightMm;

  bool matchesFamily(Family f) => f == family || altFamilies.contains(f);

  /// اللي بيتقال لما نتأكد
  String get spoken => 'دي ورقة $label${kind == Kind.polymer ? ' بلاستيك' : ''}';
}

/// الأوراق المتداولة. الترتيب من الأصغر.
const notes = <Denom>[
  Denom(0.25, 'خمسة وعشرين قرش', Kind.paper, Family.lilac, 129, 70, 1),
  Denom(0.5, 'خمسين قرش', Kind.paper, Family.deepViolet, 135, 70, 1, altFamilies: {Family.lilac}),
  Denom(1, 'جنيه', Kind.paper, Family.navy, 140, 70, 4, altFamilies: {Family.blueGrey}),
  Denom(5, 'خمسة جنيه', Kind.paper, Family.turquoise, 145, 70, 4, altFamilies: {Family.cyanBlue}),
  Denom(10, 'عشرة جنيه', Kind.paper, Family.palePink, 150, 70, 1, altFamilies: {Family.lilac}),
  Denom(10, 'عشرة جنيه', Kind.polymer, Family.orange, 132, 69, 1),
  Denom(20, 'عشرين جنيه', Kind.paper, Family.mint, 155, 70, 1),
  Denom(20, 'عشرين جنيه', Kind.polymer, Family.mint, 137, 69, 2),
  Denom(50, 'خمسين جنيه', Kind.paper, Family.redBrown, 160, 70, 3, altFamilies: {Family.blueGrey}),
  Denom(100, 'مية جنيه', Kind.paper, Family.cyanBlue, 165, 70, 3, altFamilies: {Family.blueGrey}),
  Denom(200, 'ميتين جنيه', Kind.paper, Family.olive, 165, 72, 3),
];

/// العملات المعدنية: مش مدعومة في النسخة دي
const coinsSupported = false;
const coinsLine = 'العملات المعدنية مش مدعومة لسه';

/// نتيجة القراءة
class Money {
  const Money(this.say, {this.confident = false, this.value, this.label});
  final String say;
  final bool confident;
  final num? value;
  final String? label;

  static const unsure = Money('مش متأكد، قربها شوية في نور واضح');
  static const flip = Money('مش شايف الرقم، اقلب الورقة على الوش التاني أو قرّبها في النور');
  static const dark = Money('الإضاءة ضعيفة، شغّل الكشاف أو قرّب الورقة للنور');
  static const cropped = Money('الورقة قريبة زيادة أو مقطوعة من الحرف، ابعدها شوية عشان تبان كلها');
}

/// الأرقام اللي بتتكتب على الورقة، شرقي وعادي
String _valueText(num v) {
  if (v == v.roundToDouble()) return v.round().toString();
  return v == 0.25 ? '0.25' : '0.5';
}

/// حروف الأرقام الهندية للشكل التاني
const _indicDigits = {'0': '٠', '1': '١', '2': '٢', '3': '٣', '4': '٤', '5': '٥', '6': '٦', '7': '٧', '8': '٨', '9': '٩'};
String _indicText(num v) => _valueText(v).split('').map((c) => _indicDigits[c] ?? c).join();

/// قياس الصورة: عيلة اللون ونسبة الطول للعرض والمساحة وهل الورقة لامسة طرف الكادر أو ضلمة
class Stats {
  const Stats(this.family, this.aspect, this.coverage, {this.dark = false, this.touchesEdge = false});
  final Family family;
  final double aspect;
  final double coverage;
  final bool dark;
  final bool touchesEdge;
}

class MoneyReader {
  /// لون البكسل → عيلة اللون
  static Family familyOf(num r, num g, num b) {
    final maxC = max(r, max(g, b)), minC = min(r, min(g, b));
    final v = maxC / 255;
    final s = maxC == 0 ? 0.0 : (maxC - minC) / maxC;
    if (v < 0.12) return Family.unknown; // ضلمة
    if (s < 0.10) return Family.unknown; // رمادي/أبيض
    double h;
    if (maxC == r) {
      h = 60 * (((g - b) / (maxC - minC)) % 6);
    } else if (maxC == g) {
      h = 60 * ((b - r) / (maxC - minC) + 2);
    } else {
      h = 60 * ((r - g) / (maxC - minC) + 4);
    }
    if (h < 0) h += 360;
    // ٥٠ الورق أحمر بني: أغمق وأحمر أكتر من برتقالي البوليمر
    if ((h >= 345 || h < 10 || (h < 30 && v < 0.6)) && s > 0.25) return Family.redBrown;
    if (h >= 10 && h < 40 && s > 0.35) return Family.orange; // ١٠ بوليمر
    if (h >= 40 && h < 90 && s > 0.15) return Family.olive; // ٢٠٠
    if (h >= 90 && h < 160 && s > 0.10) return Family.mint; // ٢٠
    // فحص ١٠٠ (أزرق سماوي فاتح/أقل تشبّعاً) قبل ٥ (تركواز أكثر تشبّعاً) عشان ما يتقاطعوش
    if (h >= 185 && h < 210 && s <= 0.30 && v > 0.55) return Family.cyanBlue; // ١٠٠
    if (h >= 160 && h < 200 && s > 0.18) return Family.turquoise; // ٥
    if (h >= 200 && h < 240 && v < 0.45) return Family.navy; // ١
    if (h >= 195 && h < 240 && s <= 0.20) return Family.blueGrey; // ٥٠ / ١ / ١٠٠
    if (h >= 250 && h < 300 && s > 0.35) return Family.deepViolet; // ٥٠ قرش
    if (h >= 250 && h < 320) return Family.lilac; // ٢٥ قرش / ١٠ ورقي
    if (h >= 300 && h < 345 && v > 0.55) return Family.palePink; // ١٠ ورقي
    return Family.unknown;
  }

  /// بيقيس من فريم الكاميرا: عيلة اللون والنسبة والمساحة.
  /// الفريم NV21 (مع احترام `bytesPerRow` لو فيه padding).
  /// بنفحص الكادر كله (مع هامش ٤٪ بس) عشان نسبة الورقة (1.84..2.36) ما تتقصّش بنافذة ضيقة.
  Stats? stats(Uint8List bytes, int w, int h, {int? bytesPerRow}) {
    if (w <= 0 || h <= 0) return null;
    final stride = (bytesPerRow != null && bytesPerRow >= w) ? bytesPerRow : w;
    final uvBase = stride * h;
    if (bytes.length < uvBase + stride) return null;

    final startY = (h * 0.04).round();
    final endY = (h * 0.96).round();
    final startX = (w * 0.04).round();
    final endX = (w * 0.96).round();
    final step = max(2, min(w, h) ~/ 90);

    // نستخدم منطقة الوسط بس لحساب متوسط لون الورقة، عشان الخلفية عند الأطراف ما تبوّظش اللون
    final coreStartY = (h * 0.28).round();
    final coreEndY = (h * 0.72).round();
    final coreStartX = (w * 0.25).round();
    final coreEndX = (w * 0.75).round();

    var rs = 0.0, gs = 0.0, bs = 0.0, lumaSum = 0.0, nCore = 0, nAll = 0;
    final samples = <(int, int, int, int, int)>[];
    for (var y = startY; y < endY; y += step) {
      final yRow = y * stride;
      final uvRow = uvBase + (y >> 1) * stride;
      for (var x = startX; x < endX; x += step) {
        final yIdx = yRow + x;
        final uvIdx = uvRow + (x & ~1);
        if (yIdx >= bytes.length || uvIdx + 1 >= bytes.length) continue;
        final luma = bytes[yIdx];
        final cr = bytes[uvIdx] - 128, cb = bytes[uvIdx + 1] - 128;
        final r = (luma + 1.402 * cr).clamp(0, 255);
        final g = (luma - 0.344 * cb - 0.714 * cr).clamp(0, 255);
        final b = (luma + 1.772 * cb).clamp(0, 255);
        lumaSum += luma;
        nAll++;
        samples.add((x, y, r.toInt(), g.toInt(), b.toInt()));
        if (x >= coreStartX && x < coreEndX && y >= coreStartY && y < coreEndY) {
          rs += r;
          gs += g;
          bs += b;
          nCore++;
        }
      }
    }
    if (nAll < 80 || nCore < 20) return null;
    final dark = (lumaSum / nAll) < 42;
    final mr = rs / nCore, mg = gs / nCore, mb = bs / nCore;
    final family = familyOf(mr, mg, mb);

    // حدود الكتلة اللي لونها قريب من المتوسط: ده شكل الورقة
    var minX = w, maxX = -1, minY = h, maxY = -1, count = 0;
    for (final (x, y, r, g, b) in samples) {
      final d = sqrt(pow(r - mr, 2) + pow(g - mg, 2) + pow(b - mb, 2));
      if (d > 70) continue;
      count++;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
    if (maxX <= minX || maxY <= minY) return null;
    final bw = (maxX - minX).toDouble(), bh = (maxY - minY).toDouble();
    final aspect = max(bw, bh) / max(1.0, min(bw, bh));
    final coverage = count / nAll;
    final touchesEdge = (minX <= startX + step && maxX >= endX - step) || (minY <= startY + step && maxY >= endY - step);
    return Stats(family, aspect, coverage, dark: dark, touchesEdge: touchesEdge);
  }

  /// القرار: فريمين على الأقل متفقين + لون متوافق + شكل معقول. أي خلاف = مش متأكد
  Money decide(List<String> frameTexts, Stats? stats) {
    if (stats != null && stats.dark) return Money.dark;
    if (frameTexts.length < 2) return Money.unsure;

    final readings = <Set<num>>[];
    for (final rawText in frameTexts) {
      final text = fixDigits(rawText);
      final found = <num>{};
      final isPiastres = _piastreHint.hasMatch(text);
      for (final d in notes) {
        // لو مكتوب "قرش" أو "PT"، ما نخلطش بين 50 قرش و50 جنيه
        if (isPiastres && (d.value == 50 || d.value == 25)) continue;
        if (_hasValue(rawText, d.value) || _hasValue(text, d.value)) {
          found.add(d.value);
        }
      }
      if (isPiastres) {
        if (_hasNumber(text, '50') || _hasNumber(text, '0.5') || _hasNumber(text, '0.50')) found.add(0.5);
        if (_hasNumber(text, '25') || _hasNumber(text, '0.25')) found.add(0.25);
        // لو لقي قرش و٥٠ مع بعض، نشيل ٥٠ جنيه لو كانت دخلت
        if (found.contains(0.5)) found.remove(50);
      }
      readings.add(found);
    }

    // لو مفيش أي رقم اتقري خالص في الفريمين، نطلب قلب الورقة
    if (readings.every((r) => r.isEmpty)) return Money.flip;

    // لازم الفريمين يتفقوا على نفس الرقم، ورقم واحد بس
    final first = readings.first;
    for (final r in readings) {
      if (r.isEmpty || r.length != 1 || !r.containsAll(first) || !first.containsAll(r)) return Money.unsure;
    }
    if (first.length != 1) return Money.unsure;
    final value = first.single;
    final options = notes.where((n) => n.value == value).toList();

    if (stats == null) return Money.unsure;
    if (stats.coverage < 0.10) return const Money('الورقة صغيرة في الصورة، قربها شوية');

    // اللون بيقول أنهي نسخة (ورق ولا بلاستيك) وأحياناً بيأكد الفئة
    final byColour = options.where((n) => n.matchesFamily(stats.family)).toList();
    if (byColour.isEmpty) {
      // لون مش من عيلة الورقة اللي اتقريت: نرفض بدل ما نخمّن
      return Money.unsure;
    }
    if (byColour.length > 1) {
      // ١٠ ورقي ضد بوليمر أو ٢٠ ورقي ضد بوليمر: الشكل بيفرّق
      byColour.sort((a, b) => (a.ratio - stats.aspect).abs().compareTo((b.ratio - stats.aspect).abs()));
    }
    final pick = byColour.first;
    // النسبة لازم تكون قريبة من نسبة الورقة الحقيقية (±٨٪)
    if ((stats.aspect - pick.ratio).abs() > pick.ratio * 0.08) {
      if (stats.touchesEdge) return Money.cropped;
      return Money.unsure;
    }
    return Money(pick.spoken, confident: true, value: pick.value, label: pick.label);
  }
}

final _piastreHint = RegExp(r'(قرش|قروش|piastre|p\.?\s*t\.?)', caseSensitive: false);

/// الرقم موجود في النص كرقم لوحده، شرقي أو عادي، ومن غير ما يمسك جزء من رقم عشري زي 5.25
bool _hasValue(String text, num value) {
  final forms = {_valueText(value), _indicText(value)};
  if (value == 0.5) forms.addAll({'0.50', '٠.٥٠', '٠,٥', '٠,٥٠', '0,5', '0,50'});
  if (value == 0.25) forms.addAll({'٠,٢٥', '0,25'});
  for (final form in forms) {
    if (_hasNumber(text, form)) return true;
  }
  return false;
}

bool _hasNumber(String text, String form) {
  final pattern = RegExp(
    '(^|[^0-9\u0660-\u0669\u06F0-\u06F9.,])${RegExp.escape(form)}([^0-9\u0660-\u0669\u06F0-\u06F9.,]|\$)',
  );
  return pattern.hasMatch(text);
}

/// نسبة الطول للعرض من قياس الورقة الحقيقية، للاختبار
double ratioOf(num value, {Kind kind = Kind.paper}) {
  final n = notes.firstWhere((d) => d.value == value && d.kind == kind);
  return n.ratio;
}

/// عدد البكسلات اللي ممكن نثق فيها في فريم NV21
bool nv21LooksSane(Uint8List bytes, int w, int h, {int? bytesPerRow}) {
  if (w <= 0 || h <= 0) return false;
  final stride = (bytesPerRow != null && bytesPerRow >= w) ? bytesPerRow : w;
  return bytes.length >= stride * h + stride;
}
