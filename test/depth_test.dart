// اختبار انحدار لحدود كشف الأرض. شغّله بعد أي تعديل:  flutter test
// الحالات الحقيقية: دوس "سجّل حالة" في وضع المشي، وسمّي الملف بالنتيجة الصح
// (clear_ أو drop_ أو obstacle_ أو step_ أو unsure_ أو unknown_) وحطه في test/fixtures
import 'dart:io';
import 'package:ai_app/depth.dart';
import 'package:flutter_test/flutter_test.dart';

/// أرض مستوية: العمق المقلوب بيزيد بخط مستقيم مع الصفوف
List<List<double>> scene([double Function(int y, int x)? change]) =>
    List.generate(256, (y) => List.generate(256, (x) => 0.01 * y + (change?.call(y, x) ?? 0.0)));

void main() {
  Ground run(List<List<double>> m) => Depth().analyze(m);

  test('أرض مستوية', () => expect(run(scene()), Ground.clear));
  test('حاجة قدامك', () => expect(run(scene((y, x) => y >= 130 && y < 190 && x >= 80 && x < 180 ? 0.5 : 0.0)), Ground.obstacle));
  test('نزلة', () => expect(run(scene((y, x) => y < 170 ? -0.5 : 0.0)), Ground.drop));
  test('عتبة نازلة: نوعها down', () {
    final d = Depth();
    expect(d.analyze(scene((y, x) => y < 170 ? -0.12 : 0.0)), Ground.step);
    expect(d.stepKind, StepKind.down);
    expect(d.advice, contains('نازلة'));
  });
  test('عتبة طالعة: نوعها up', () {
    final d = Depth();
    expect(d.analyze(scene((y, x) => y < 170 ? 0.12 : 0.0)), Ground.step);
    expect(d.stepKind, StepKind.up);
    expect(d.advice, contains('طالعة'));
  });
  test('مفيش أرض باينة', () => expect(run(List.generate(256, (_) => List.filled(256, 1.0))), Ground.unknown));
  test('ميل سالب (سقف/حيطة) لا يُعتبر عائقاً في blocked', () {
    final rows = List<double>.generate(256, (y) => 2.5 - 0.01 * y);
    final map = List.generate(256, (y) => List.filled(256, rows[y]));
    expect(Depth.blocked(map, rows, 96, 160), isFalse);
  });
  test('قيم NaN لا تسبّب انهيار وتُرجع unknown', () {
    final rows = List<double>.generate(256, (y) => y == 200 ? double.nan : 0.01 * y);
    expect(Depth.judge(rows), Ground.unknown);
  });
  test('blocked يحترم groundFrom ولا يعتبر السماء عائقاً', () {
    final map = scene((y, x) => y < 155 && x >= 96 && x < 160 ? 0.8 : 0.0);
    final rows = List<double>.generate(256, (y) => 0.01 * y);
    expect(Depth.blocked(map, rows, 96, 160, 160), isFalse);
  });
  test('بكسل واحد شاذ لا يضخّم قوة العتبة', () {
    final d = Depth();
    final map = scene((y, x) {
      var v = y < 170 ? -0.11 : 0.0;
      if (y < 170 && x == 120) v = -5.0; // شوشرة شديدة في عمود واحد
      return v;
    });
    expect(d.analyze(map), Ground.step);
    expect(d.power, lessThan(3.0));
  });
  test('على الحد', () {
    final rows = List<double>.generate(256, (y) => 0.01 * y + (y >= 180 && y < 190 ? 0.3 : 0.0));
    expect(Depth.judge(rows), Ground.unsure);
  });

  test('الكاميرا مرفوعة جداً: مش شايف أرض كفاية للحكم على الحفر', () {
    final rows = List<double>.generate(256, (y) => y < 163 ? 1.63 : 0.01 * y);
    expect(Depth.judge(rows, 183), Ground.unknown);
  });

  test('الكاميرا مرفوعة باعتدال: السما مش حفرة', () {
    final rows = List<double>.generate(256, (y) => y < 150 ? 1.50 : 0.01 * y);
    expect(Depth.judge(rows, 170), isNot(Ground.drop));
  });

  test('المسافة من أقرب صف للرِّجل مش أبعد صف', () {
    final depth = Depth()..analyze(scene((y, x) => y >= 130 && y < 190 && x >= 80 && x < 180 ? 0.5 : 0.0));
    expect(depth.lastRow, 189);
  });

  final folder = Directory('test/fixtures');
  for (final file in folder.existsSync() ? folder.listSync().whereType<File>() : <File>[]) {
    final name = file.uri.pathSegments.last;
    if (!name.endsWith('.bin')) continue;
    test(name, () {
      final values = file.readAsBytesSync().buffer.asFloat32List();
      final map = List.generate(256, (y) => List.generate(256, (x) => values[y * 256 + x].toDouble()));
      expect(run(map).name, name.split('_').first);
    });
  }
}
