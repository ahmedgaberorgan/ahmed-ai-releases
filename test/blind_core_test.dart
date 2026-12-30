import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:ai_app/contacts.dart';
import 'package:ai_app/distance.dart';
import 'package:ai_app/frame_utils.dart';
import 'package:ai_app/labels.dart';
import 'package:ai_app/ocr.dart';
import 'package:ai_app/tones.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('frame_utils', () {
    test('packNv21Stride يزيل padding بنجاح', () {
      const w = 4, h = 4, stride = 8;
      final src = Uint8List(stride * h + stride * (h ~/ 2));
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          src[y * stride + x] = y * 10 + x;
        }
        src[y * stride + w] = 255; // padding byte
      }
      for (var y = 0; y < h ~/ 2; y++) {
        for (var x = 0; x < w; x++) {
          src[stride * h + y * stride + x] = 100 + y * 10 + x;
        }
      }
      final packed = packNv21Stride(src, w, h, stride);
      expect(packed.length, w * h + w * (h ~/ 2));
      expect(packed[0], 0);
      expect(packed[4], 10);
      expect(packed[w * h], 100);
    });

    test('yuv420ToNv21 يرتّب V ثم U بشكل صحيح', () {
      const w = 4, h = 4;
      final y = Uint8List.fromList(List.filled(w * h, 128));
      final u = Uint8List.fromList([10, 20, 30, 40]);
      final v = Uint8List.fromList([210, 220, 230, 240]);
      final nv21 = yuv420ToNv21(
        yPlane: y,
        yRowStride: w,
        uPlane: u,
        uRowStride: 2,
        uPixelStride: 1,
        vPlane: v,
        vRowStride: 2,
        vPixelStride: 1,
        width: w,
        height: h,
      );
      expect(nv21.length, 24);
      expect(nv21.sublist(16, 20), [210, 10, 220, 20]);
      expect(nv21.sublist(20, 24), [230, 30, 240, 40]);
    });

    test('lumaBrightness يتجاهل أصفار padding في الصفوف', () {
      const w = 64, h = 64, stride = 128;
      final src = Uint8List(stride * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          src[y * stride + x] = 200; // إضاءة عالية فعلياً
        }
        // النصف التاني كله أصفار padding
      }
      expect(lumaBrightness(src, w, h, bytesPerRow: stride), 200);
    });

    test('nv21ToSquareRgb يدور الصورة 90 درجة صح', () {
      const w = 4, h = 4;
      final nv21 = Uint8List(w * h + w * (h ~/ 2));
      nv21.fillRange(w * h, nv21.length, 128); // محايد (رمادي)
      // الزاوية السفلية اليسرى (x=0, y=3) بيضاء، الباقي أسود
      nv21[3 * w + 0] = 255;
      final rgb = nv21ToSquareRgb(nv21, w, h, 90, 4);
      // بعد تدوير 90 درجة مع العقارب، النقطة (0,3) تبقى أعلى يسار (row=0, col=0)
      expect(rgb[0], greaterThan(240));
      expect(rgb[(3 * 4 + 3) * 3], lessThan(10));
    });
  });

  group('distance', () {
    test('يحمي من NaN والقيم الشاذة', () {
      expect(pitchDown(double.nan, 0, 9.8), 0);
      expect(horizonRow(double.infinity, 67), 128);
      expect(meters(0.8, double.nan), isNull);
      expect(meters(0.8, 30, 0), isNull);
      expect(stepsText(0), 'قريب جداً');
      expect(stepsText(0.65), 'خطوة');
      expect(stepsText(1.3), 'خطوتين');
      expect(stepsText(3.25), '5 خطوات');
      expect(stepsText(8.0), '12 خطوة');
    });
  });

  group('ocr', () {
    test('spokenText يحافظ على العربي حتى لو ML Kit قرأ حرف أو رقم لاتيني', () {
      final read = Read(
        latin: '2025\nEXP',
        arabic: '...\nباراسيتامول 500 مجم\nلخفض الحرارة وتسكين الألم',
        lines: [
          TextLine('EXP', 20, const Rect.fromLTWH(0, 0, 30, 20)),
          TextLine('2025', 18, const Rect.fromLTWH(0, 22, 40, 18)),
        ],
      );
      final spoken = read.spokenText();
      expect(spoken, contains('باراسيتامول'));
      expect(spoken, contains('لخفض الحرارة'));
      expect(spoken, isNot(contains('...')));
      expect(spoken, contains('EXP'));
    });

    test('fixDigits يحوّل الأرقام الهندية والفارسية', () {
      expect(fixDigits('٠١٢٣٤٥٦٧٨٩'), '0123456789');
      expect(fixDigits('۰۱۲۳۴۵۶۷۸۹'), '0123456789');
    });
  });

  group('contacts', () {
    test('يستخرج الاسم العربي ويتجاهل Mobile و www ويفهم 0020', () {
      final read = Read(
        latin: 'Mobile\nwww.example.com\n00201012345678\nahmed@example.com',
        arabic: 'أحمد محمود\nمهندس برمجيات',
        lines: [
          TextLine('Mobile', 30, const Rect.fromLTWH(0, 0, 60, 30)),
          TextLine('www.example.com', 20, const Rect.fromLTWH(0, 30, 120, 20)),
        ],
      );
      final card = parseCard(read);
      expect(card, isNotNull);
      expect(card!.name, 'أحمد محمود');
      expect(card.title, 'مهندس برمجيات');
      expect(card.phone, '01012345678');
      expect(card.email, 'ahmed@example.com');
      expect(card.spoken, contains('آت'));
    });
  });

  group('labels', () {
    test('يتضمن عوائق الشارع والبيت الأساسية المطابقة للموديل', () {
      expect(cocoNames[6], 'قطر');
      expect(cocoNames[9], 'إشارة مرور');
      expect(cocoNames[13], 'عداد ركن');
      expect(onFloor.contains(6), isTrue);
      expect(indoorOnly.contains(76), isTrue);
      expect(indoorOnly.contains(6), isFalse);
    });
  });

  group('tones', () {
    test('toneWav ينتج ملف WAV سليم ومخزن مؤقتاً', () {
      final a = toneWav(Tone.drop);
      final b = toneWav(Tone.drop);
      expect(identical(a, b), isTrue);
      expect(String.fromCharCodes(a.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(a.sublist(8, 12)), 'WAVE');
      expect(a.length, greaterThan(44));
    });
  });
}
