import 'dart:typed_data';

import 'package:ai_app/reflex.dart';
import 'package:ai_app/see.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('comingText', () {
    test('ينطق النوع والاتجاه وصياغة جاي/جاية بشكل صحيح', () {
      expect(comingText(2, 'عربية', 'على شمالك', true), 'عربية جاية على شمالك');
      expect(comingText(1, 'عجلة', 'قدامك', true), 'عجلة جاية قدامك');
      expect(comingText(7, 'عربية نقل', 'على يمينك', true), 'عربية نقل جاية على يمينك');
      expect(comingText(0, 'شخص', 'قدامك', true), 'شخص جاي قدامك');
      expect(comingText(5, 'أتوبيس', 'على شمالك', true), 'أتوبيس جاي على شمالك');
      expect(comingText(3, 'موتوسيكل', 'على يمينك', true), 'موتوسيكل جاي على يمينك');
      expect(comingText(2, 'عربية', 'قدامك', false), 'عربية قدامك، فاضل ثواني');
    });
  });

  group('Track', () {
    final t0 = DateTime(2026, 12, 25, 1, 0, 0);

    test('أول قياس سرعة لا يُقسم على 2 ويكتشف التصادم بعد 3 لقطات', () {
      final a = Track.next(const [], 2, 0.5, 0.10, t0);
      expect(a.age, 0);
      expect(a.collides, isFalse);

      final t1 = t0.add(const Duration(milliseconds: 500));
      final b = Track.next([a], 2, 0.5, 0.15, t1);
      expect(b.age, 1);
      expect(b.rate, closeTo(0.10, 0.001));
      expect(b.collides, isFalse);

      final t2 = t1.add(const Duration(milliseconds: 500));
      final c = Track.next([b], 2, 0.5, 0.20, t2);
      expect(c.age, 2);
      expect(c.collides, isFalse);

      final t3 = t2.add(const Duration(milliseconds: 500));
      final d = Track.next([c], 2, 0.5, 0.25, t3);
      expect(d.age, 3);
      expect(d.collides, isTrue);
    });

    test('لا يعيد استخدام نفس الـ Track لجسمين من نفس الفئة في نفس الفريم', () {
      final old = [Track(2, 0.5, 0.15, t0, 0.05, 2)];
      final used = <int>{};
      final t1 = t0.add(const Duration(milliseconds: 400));

      final first = Track.next(old, 2, 0.51, 0.18, t1, used: used);
      final second = Track.next(old, 2, 0.52, 0.17, t1, used: used);

      expect(first.age, 3);
      expect(second.age, 0);
    });

    test('يتجاهل التتبع القديم الأكبر من ثانية ونصف', () {
      final old = [Track(2, 0.5, 0.18, t0, 0.08, 3)];
      final tLate = t0.add(const Duration(milliseconds: 1600));
      final next = Track.next(old, 2, 0.5, 0.20, tLate);
      expect(next.age, 0);
      expect(next.collides, isFalse);
    });

    test('الجسم اللي بيبعد عن نص الصورة بيتصنّف معدي مش تصادم', () {
      final old = [Track(2, 0.60, 0.18, t0, 0.08, 2)];
      final t1 = t0.add(const Duration(milliseconds: 500));
      final next = Track.next(old, 2, 0.68, 0.22, t1);
      expect(next.collides, isFalse);
    });
  });

  group('squareFromNv21', () {
    test('يحترم bytesPerRow والدوران 90 درجة', () {
      const w = 4, h = 4, stride = 8;
      final buf = Uint8List(stride * h + stride * (h ~/ 2));
      buf.fillRange(stride * h, buf.length, 128);
      // بكسل أبيض أسفل اليسار (x=0, y=3)
      buf[3 * stride + 0] = 255;

      final rgb = squareFromNv21(Frame(buf, w, h, 90, bytesPerRow: stride), 4);
      expect(rgb[0], greaterThan(240));
      expect(rgb[(3 * 4 + 3) * 3], lessThan(10));
    });
  });
}
