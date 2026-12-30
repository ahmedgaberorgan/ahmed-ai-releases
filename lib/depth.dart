import 'dart:math';
import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import 'frame_utils.dart';

enum Ground { clear, drop, obstacle, step, unsure, unknown }

/// اتجاه العتبة أو السلمة اللي اتلقت: طلعة (عتبة/سلمة طالعة) ولا نزلة (رصيف/سلم نازل)
enum StepKind { none, up, down }

/// معاملات خط الأرض المستقيم: `value ≈ a * y + b` على الصفوف 190..250
class _GroundLine {
  const _GroundLine(this.a, this.b, this.unit, this.rmse);
  final double a;
  final double b;
  final double unit;
  final double rmse;

  double at(int y) => a * y + b;
}

/// تقدير العمق على الموبايل (MiDaS) وبعدين بندوّر على أي كسر في استواء الأرض
class Depth {
  Interpreter? _model;
  IsolateInterpreter? _runner;
  bool _outIs3d = false;

  /// لو فيه حاجة في النص (حتى لو رفيعة زي العمود)، أنهي ناحية فيها مساحة
  String? advice;

  /// نوع العتبة اللي اتلقت (طلعة ولا نزلة) عشان التنبيه يكون أوضح للكفيف
  StepKind stepKind = StepKind.none;

  /// مقاس الموديل الشغال: 256، أو 192 لو الموبايل بطيء
  int size = 256;

  /// آخر خريطة عمق (256×256)، بتتسجل لاختبار الانحدار
  List<List<double>>? lastMap;

  /// أرقام آخر قرار، للوج
  String stats = '';

  /// أقرب صف للرِّجل فيه الخلل (حفرة/عائق/عتبة)، عشان نحسب بعده المسافة
  int? lastRow;

  /// قوة الحكم: قد إيه الخلل عدّى الحد. ١ على الحد بالظبط، وكل ما زاد يبقى أوضح.
  /// الرفلكس بيطلب ١.٥ على الأقل، عشان الأرض المستوية ما تتقالش عليها حفرة
  double power = 0;
  double _edgePower = 0;
  StepKind _edgeKind = StepKind.none;

  /// أول صف نتأكد فيه من النزلة والعتبة؛ بينزل لما الكاميرا تترفع عشان السما ما تتحسبش حفرة
  int groundFrom = 130;
  bool get ready => _runner != null;

  /// بافر مسطح قابل لإعادة الاستخدام لتقليل الضغط على الذاكرة أثناء المشي
  Float32List? _normBuf;

  /// حساب خط الانحدار للأرض المستوية (الصفوف 190..250) مرة واحدة وبحماية من NaN/Zero.
  static _GroundLine? _fitGround(List<double> p) {
    if (p.length < 251) return null;
    var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0;
    const n = 61;
    for (var y = 190; y <= 250; y++) {
      final v = p[y];
      if (!v.isFinite) return null;
      sx += y;
      sy += v;
      sxx += y * y;
      sxy += y * v;
    }
    final denom = n * sxx - sx * sx;
    if (denom == 0 || !denom.isFinite) return null;
    final a = (n * sxy - sx * sy) / denom;
    final b = (sy - a * sx) / n;
    if (!a.isFinite || !b.isFinite || a <= 0) return null;
    final unit = a * 60;
    var error = 0.0;
    for (var y = 190; y <= 250; y++) {
      final diff = p[y] - (a * y + b);
      error += diff * diff;
    }
    final rmse = sqrt(error / n);
    if (!rmse.isFinite) return null;
    return _GroundLine(a, b, unit, rmse);
  }

  /// ينقل لنسخة 192. لو إحنا عليها أصلاً مفيش حاجة تتعمل
  Future<bool> shrink() async {
    if (size == 192 && _runner != null) return true;
    try {
      final model = await Interpreter.fromAsset('assets/midas192.tflite', options: InterpreterOptions()..threads = 4);
      // اسم الملف مش ضمان: لو مقاسه الحقيقي مش 192 يبقى مفيش نسخة أصغر
      if (model.getInputTensor(0).shape[1] != 192) {
        model.close();
        return false;
      }
      final outShape = model.getOutputTensor(0).shape;
      final runner = await IsolateInterpreter.create(address: model.address);
      await _runner?.close();
      _model?.close();
      _model = model;
      _runner = runner;
      size = 192;
      _outIs3d = outShape.length == 3;
      _normBuf = null;
      return true;
    } catch (_) {
      return false;
    }
  }

  static bool blocked(List<List<double>> m, List<double> p, int from, int to, [int groundFrom = 130]) {
    final line = _fitGround(p);
    if (line == null) return false;
    final startY = max(130, groundFrom);
    if (startY >= 190) return false;
    final threshold = 0.4 * line.unit;
    final stripBuf = List<double>.filled(16, 0.0);
    for (var x = from; x + 16 <= to; x += 8) {
      var higher = 0;
      for (var y = startY; y < 190; y++) {
        final row = m[y];
        for (var k = 0; k < 16; k++) {
          final v = row[x + k];
          stripBuf[k] = v.isFinite ? v : line.at(y);
        }
        stripBuf.sort();
        if (stripBuf[8] - line.at(y) > threshold) higher++;
      }
      // لما الكاميرا تبقى مرفوعة ونطاق الفحص يقصر، بنعدّل العدد المطلوب بنسبة منطقية
      final span = 190 - startY;
      final need = min(12, max(6, (span * 0.2).ceil()));
      if (higher >= need) return true;
    }
    return false;
  }

  /// 192 هو اللي بيتحزم مع التطبيق (نفس الأوزان بمقاس أصغر)، و256 اختياري لو موجود
  Future<void> load() async {
    for (final asset in const ['assets/midas192.tflite', 'assets/midas.tflite']) {
      try {
        final model = await Interpreter.fromAsset(asset, options: InterpreterOptions()..threads = 4);
        final inShape = model.getInputTensor(0).shape;
        final outShape = model.getOutputTensor(0).shape;
        _model = model;
        _runner = await IsolateInterpreter.create(address: model.address);
        size = inShape.length >= 3 ? inShape[1] : 192; // المقاس من الموديل نفسه، مش من اسمه
        _outIs3d = outShape.length == 3;
        _normBuf = null;
        return;
      } catch (_) {
        // جرّب اللي بعده
      }
    }
    throw 'موديل العمق مش موجود في الـ assets';
  }

  Future<Ground> look(CameraImage image, int rotation) async {
    final runner = _runner;
    if (runner == null) return Ground.unknown;
    final n = size;
    final rgb = uprightRgb(image, rotation, n);
    final norm = _normInto(rgb);
    final input = norm.reshape([1, n, n, 3]);
    final outputShape = _outIs3d ? [1, n, n] : [1, n, n, 1];
    final output = Float32List(n * n).reshape(outputShape);
    await runner.run(input, output);
    // الحدود كلها متظبطة على شبكة 256، فبنقرا المخرج على نفس الشبكة
    final outGrid = output[0] as List;
    final map = List<List<double>>.generate(256, (y) {
      final sy = (y * n) ~/ 256;
      final srcRow = outGrid[sy] as List;
      return List<double>.generate(256, (x) {
        final sx = (x * n) ~/ 256;
        final cell = srcRow[sx];
        final raw = _outIs3d ? (cell as num).toDouble() : ((cell as List)[0] as num).toDouble();
        return raw.isFinite ? raw : 0.0;
      });
    });
    lastMap = map;
    return analyze(map);
  }

  /// كل القرار من خريطة العمق. الاختبارات بتنادي نفس الدالة دي
  Ground analyze(List<List<double>> map) {
    final rows = List<double>.generate(256, (y) {
      final row = map[y];
      final line = <double>[for (var x = 88; x < 168; x += 4) row[x].isFinite ? row[x] : 0.0]..sort();
      return line[line.length ~/ 2];
    });
    var ground = judge(rows, groundFrom);
    lastRow = _badRow(rows, ground, groundFrom);
    advice = null;
    stepKind = StepKind.none;
    power = strength(rows, ground, groundFrom);
    stats = ground.name;
    if (ground == Ground.unknown) {
      power = 0;
      return ground;
    }
    if (blocked(map, rows, 96, 160, groundFrom)) {
      final left = !blocked(map, rows, 30, 96, groundFrom);
      final right = !blocked(map, rows, 160, 226, groundFrom);
      advice = right && !left
          ? 'حاجة قدامك. مش شايف عائق يمين، جسّ بالعصاية'
          : left && !right
              ? 'حاجة قدامك. مش شايف عائق شمال، جسّ بالعصاية'
              : right && left
                  ? 'حاجة قدامك. يمينك وشمالك أوسع، جسّ بالعصاية'
                  : 'قدامك ويمينك وشمالك فيه عوائق';
      if (ground != Ground.drop) ground = Ground.obstacle;
      // لو عمود النص ما حددش صف، نعتبره قريب بدل ما نسكت
      lastRow ??= 189;
      // العائق العريض اللي بيسدّ نص الصورة حكمه قوي أصلاً
      power = max(power, 2.0);
    } else if ((ground == Ground.clear || ground == Ground.unsure) && edge(map, rows, groundFrom)) {
      ground = Ground.step;
      power = _edgePower;
      stepKind = _edgeKind;
      advice = switch (stepKind) {
        StepKind.up => 'اقف. عتبة أو سلمة طالعة قدامك',
        StepKind.down => 'اقف. نزلة رصيف أو سلمة نازلة قدامك',
        StepKind.none => null,
      };
    }
    stats = stepKind == StepKind.none ? ground.name : '${ground.name}_${stepKind.name}';
    return ground;
  }

  /// عتبة أو سلمة: قفزة في العمق على نفس الصف بعرض الطريق كله.
  /// بنستخدم الوسيط (median) بدل أعلى عمود واحد عشان الشوشرة ما تطلّعش إنذار غلط.
  bool edge(List<List<double>> m, List<double> p, [int from = 130]) {
    final line = _fitGround(p);
    if (line == null) return false;
    final limit = 0.15 * line.unit;
    if (limit <= 0) return false;
    _edgePower = 0;
    _edgeKind = StepKind.none;
    final jumps = List<double>.filled(15, 0.0); // (184 - 72) / 8 + 1 = 15 عمود
    // من تحت لفوق: أول عتبة نقابلها هي الأقرب للرِّجل
    for (var y = 234; y >= max(134, from + 4); y -= 2) {
      var up = 0, down = 0, total = 0;
      for (var x = 72; x <= 184; x += 8) {
        final jump = m[y + 3][x] - m[y - 3][x] - line.a * 6;
        if (!jump.isFinite) continue;
        if (total < jumps.length) jumps[total] = jump;
        total++;
        if (jump > limit) up++;
        if (jump < -limit) down++;
      }
      if (total == 0) continue;
      final isUp = up >= total * 0.85;
      final isDown = down >= total * 0.85;
      if (isUp || isDown) {
        final sorted = jumps.sublist(0, total)..sort();
        // الوسيط بدل أقصى قيمة عشان بكسل شاذ ما يكبّرش قوة الحكم بالغلط
        final medianJump = sorted[total ~/ 2].abs();
        _edgePower = medianJump / limit;
        // في MiDaS العمق المقلوب أكبر = أقرب (أعلى)؛ فـ m[y+3] - m[y-3] > limit معناها
        // إن الصف الأبعد (فوق) أعمق فجأة (نزلة/رصيف نازل)، والعكس عتبة طالعة
        _edgeKind = isUp ? StepKind.down : StepKind.up;
        lastRow = y;
        return true;
      }
    }
    return false;
  }

  /// أقرب صف (الأسفل في الصورة) خارج عن خط الأرض، ومعاه صفين فوقه عشان الشوشرة.
  int? _badRow(List<double> p, Ground g, [int from = 130]) {
    if (g != Ground.drop && g != Ground.obstacle) return null;
    final line = _fitGround(p);
    if (line == null) return null;
    var run = 0;
    for (var y = 189; y >= 130; y--) {
      final r = p[y] - line.at(y);
      final bad = g == Ground.obstacle ? r > 0.4 * line.unit : y >= from && r < -0.5 * line.unit;
      run = bad ? run + 1 : 0;
      if (run == 3) return y + 2;
    }
    return null;
  }

  /// الأرض المستوية عمقها المقلوب بيزيد بخط مستقيم مع الصفوف، فأي خروج عنه مهم
  static Ground judge(List<double> p, [int from = 130]) {
    final line = _fitGround(p);
    if (line == null) return Ground.unknown;
    if (line.rmse > 0.25 * line.unit) return Ground.unknown;
    var higher = 0, lower = 0;
    for (var y = 130; y < 190; y++) {
      final r = p[y] - line.at(y);
      if (r > 0.4 * line.unit) higher++;
      if (y >= from && r < -0.5 * line.unit) lower++;
    }
    if (higher >= 12) return Ground.obstacle;
    if (lower >= 12) return Ground.drop;
    // لو الكاميرا مرفوعة لدرجة إن مفيش حتى 12 صف أرض فوق خط الأساس، مش هنقدر نضمن إن مفيش حفرة
    if (190 - from < 12) return Ground.unknown;
    // قريب من الحد: مش بنقول "مفيش"، بنقول مش متأكد
    if (higher >= 8 || lower >= 8) return Ground.unsure;
    return Ground.clear;
  }

  /// قد إيه العدّاد عدّى حد الحكم. ١ يعني على الحد بالظبط
  static double strength(List<double> p, Ground g, [int from = 130]) {
    if (g != Ground.drop && g != Ground.obstacle) return 0;
    final line = _fitGround(p);
    if (line == null) return 0;
    var higher = 0, lower = 0;
    for (var y = 130; y < 190; y++) {
      final r = p[y] - line.at(y);
      if (r > 0.4 * line.unit) higher++;
      if (y >= from && r < -0.5 * line.unit) lower++;
    }
    final result = (g == Ground.drop ? lower : higher) / 12;
    return result.isFinite ? result : 0;
  }

  Float32List _normInto(Uint8List rgb) {
    const mean0 = 0.485, mean1 = 0.456, mean2 = 0.406;
    const invStd0 = 1 / 0.229, invStd1 = 1 / 0.224, invStd2 = 1 / 0.225;
    final buf = (_normBuf != null && _normBuf!.length == rgb.length)
        ? _normBuf!
        : (_normBuf = Float32List(rgb.length));
    for (var i = 0; i + 2 < rgb.length; i += 3) {
      buf[i] = (rgb[i] / 255.0 - mean0) * invStd0;
      buf[i + 1] = (rgb[i + 1] / 255.0 - mean1) * invStd1;
      buf[i + 2] = (rgb[i + 2] / 255.0 - mean2) * invStd2;
    }
    return buf;
  }

  Future<void> close() async {
    await _runner?.close();
    _runner = null;
    _model?.close();
    _model = null;
    _normBuf = null;
  }
}

/// NV21/YUV420 لصورة RGB مربعة ومعدولة مع احترام `bytesPerRow`
Uint8List uprightRgb(CameraImage image, int rotation, int size) =>
    cameraImageToSquareRgb(image, rotation, size);
