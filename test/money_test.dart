// قواعد قراءة الفلوس: ما ينفعش نقول رقم من دليل واحد
import 'dart:typed_data';
import 'package:ai_app/money.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final reader = MoneyReader();

  Stats at(Family family, double aspect, [double coverage = 0.4, bool dark = false, bool touchesEdge = false]) =>
      Stats(family, aspect, coverage, dark: dark, touchesEdge: touchesEdge);

  test('خمسين: رقمين متفقين ولون وشكل مظبوطين', () {
    final r = reader.decide(['50 جنيه', '50'], at(Family.redBrown, 160 / 70));
    expect(r.confident, isTrue);
    expect(r.value, 50);
  });

  test('خمسين بلون رمادي مزرق (blueGrey) بتتقبل صح', () {
    final r = reader.decide(['50', '50'], at(Family.blueGrey, 160 / 70));
    expect(r.confident, isTrue);
    expect(r.value, 50);
  });

  test('فريم واحد فقط لا يكفي للتأكيد', () {
    expect(reader.decide(['50'], at(Family.redBrown, 160 / 70)).confident, isFalse);
  });

  test('فريم واحد شاف رقم والتاني لأ: مش متأكد', () {
    expect(reader.decide(['50', 'كلام'], at(Family.blueGrey, 160 / 70)).confident, isFalse);
  });

  test('رقمين مختلفين في الفريمين: مش متأكد', () {
    expect(reader.decide(['10', '20'], at(Family.palePink, 150 / 70)).confident, isFalse);
  });

  test('الرقم صح واللون غلط: مش متأكد', () {
    // ١٠ ورقي اتقري، بس اللون برتقالي (١٠ بوليمر)
    expect(reader.decide(['10', '10'], at(Family.orange, 150 / 70)).confident, isFalse);
  });

  test('١٠ بوليمر: البرتقالي بيأكد النسخة البلاستيك', () {
    final r = reader.decide(['10', '10'], at(Family.orange, 132 / 69));
    expect(r.confident, isTrue);
    expect(r.say.contains('بلاستيك'), isTrue);
  });

  test('مية جنيه: اللون الأزرق السماوي لا يُخطأ كتركواز (٥ جنيه)', () {
    // HSV around h=192, s=0.25, v=0.70 -> RGB approx (134, 168, 179)
    expect(MoneyReader.familyOf(134, 168, 179), Family.cyanBlue);
    final r = reader.decide(['100', '100'], at(Family.cyanBlue, 165 / 70));
    expect(r.confident, isTrue);
    expect(r.value, 100);
  });

  test('رقم عشري زي 5.25 لا يتقرأ على إنه 5 جنيه', () {
    final r = reader.decide(['5.25', '5.25'], at(Family.turquoise, 145 / 70));
    expect(r.confident, isFalse);
  });

  test('خمسين قرش تتفرق عن خمسين جنيه', () {
    final r = reader.decide(['50 قرش', '50 PT'], at(Family.deepViolet, 135 / 70));
    expect(r.confident, isTrue);
    expect(r.value, 0.5);
  });

  test('الشكل مش نسبة ورقة: مش متأكد', () {
    expect(reader.decide(['100', '100'], at(Family.cyanBlue, 1.2)).confident, isFalse);
  });

  test('ورقة مقطوعة من الحرف تطلع رسالة توجيه واضحة', () {
    final r = reader.decide(['100', '100'], at(Family.cyanBlue, 1.4, 0.5, false, true));
    expect(r.confident, isFalse);
    expect(r.say, contains('ابعدها'));
  });

  test('صورة ضلمة تطلع رسالة إضاءة واضحة', () {
    final r = reader.decide(['100', '100'], at(Family.cyanBlue, 165 / 70, 0.4, true));
    expect(r.confident, isFalse);
    expect(r.say, contains('الإضاءة'));
  });

  test('الورقة صغيرة في الصورة: مش متأكد', () {
    expect(reader.decide(['100', '100'], at(Family.cyanBlue, 165 / 70, 0.05)).confident, isFalse);
  });

  test('الأرقام الهندية والفارسية بتتقري زي العادية', () {
    expect(reader.decide(['٥٠', '٥٠'], at(Family.redBrown, 160 / 70)).value, 50);
    expect(reader.decide(['۵۰', '۵۰'], at(Family.redBrown, 160 / 70)).value, 50);
  });

  test('مفيش رقم خالص: ينصح بقلب الورقة', () {
    final r = reader.decide(['', ''], at(Family.blueGrey, 160 / 70));
    expect(r.confident, isFalse);
    expect(r.say, contains('اقلب'));
  });

  test('stats يقيس نسبة ورقة 100 جنيه صح على كادر 4:3 (160×120) مع padding', () {
    const w = 160, h = 120, stride = 192;
    final buf = Uint8List(stride * h + stride * (h ~/ 2));
    // خلفية بيضاء فاتحة (y=235, v=128, u=128)
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        // ورقة 100 جنيه في النص بنسبة 2.35 (مثلاً 118×50) بلون cyanBlue تقريبي
        final inNote = x >= 21 && x < 139 && y >= 35 && y < 85;
        buf[y * stride + x] = inNote ? 160 : 235;
        final uvIdx = stride * h + (y >> 1) * stride + (x & ~1);
        buf[uvIdx] = inNote ? 102 : 128; // V (Cr)
        buf[uvIdx + 1] = inNote ? 138 : 128; // U (Cb)
      }
    }
    final st = reader.stats(buf, w, h, bytesPerRow: stride);
    expect(st, isNotNull);
    expect(st!.aspect, closeTo(118 / 50, 0.25));
    expect(st.dark, isFalse);
  });

  test('العملات المعدنية مش مدعومة', () {
    expect(coinsSupported, isFalse);
  });
}
