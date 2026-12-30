import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import 'depth.dart';
import 'distance.dart';
import 'frame_utils.dart';
import 'labels.dart';
import 'senses.dart';
import 'tones.dart';

/// رد الفعل السريع: كشف على الموبايل نفسه من غير نت، وجنبه موديل السيرفر للتفاصيل
class Reflex {
  Reflex({required this.onAlert, this.liveBusy}) {
    _tts.isLanguageAvailable('ar-EG').then((eg) async {
      if (eg == true) {
        await _tts.setLanguage('ar-EG');
      } else {
        final ok = await _tts.isLanguageAvailable('ar');
        if (ok != true) note('NO_ARABIC_VOICE');
      }
    }).catchError((_) {});
    // هزة الخطوات معناها إنك ماشي؛ من غيرها أي حاجة بتكبر هي اللي بتتحرك
    _motion = userAccelerometerEventStream().listen((e) {
      final square = e.x * e.x + e.y * e.y + e.z * e.z;
      final now = DateTime.now();
      if (square > 1.2) _moved = now;
      _stride.add(sqrt(square), now);
    }, onError: (_) {});
    _gravity = accelerometerEventStream().listen((e) {
      // تنعيم عشان هزة المشي ما تنططش الميل
      final g = _g;
      final next =
          g == null ? (e.x, e.y, e.z) : (0.9 * g.$1 + 0.1 * e.x, 0.9 * g.$2 + 0.1 * e.y, 0.9 * g.$3 + 0.1 * e.z);
      _g = next;
      _turn = holdTurn(next.$1, next.$2, _turn);
    }, onError: (_) {});
    Interpreter.fromAsset('assets/detect.tflite').then((m) {
      if (_closed) {
        m.close();
        return;
      }
      _model = m;
      // مقاسات المخرجات بتتقري من الموديل نفسه، مش مفروضة في الكود
      _outShapes = [for (final t in m.getOutputTensors()) t.shape];
      _inSize = m.getInputTensor(0).shape.length >= 3 ? m.getInputTensor(0).shape[1] : 300;
      note('DETECT_READY,IN,${_inSize},OUT,${_outShapes.map((s) => s.join('x')).join('|')}');
    }).catchError((Object e) {
      note('DETECT_LOAD_ERROR,$e');
      if (!_closed) _tts.speak('تسمية الحاجات مش شغالة');
    });
    _depth.load().catchError((_) {
      if (!_closed) _tts.speak('كشف الحفر مش شغال');
    });
    _power = Timer.periodic(const Duration(seconds: 30), (_) => _checkPower());
    _checkPower();
  }

  /// بيرجع false لو الكلام العادي لازم يستنى. العاجل بيقاطع
  final bool Function(bool urgent) onAlert;

  /// الراوي (الموديل الصوتي) بيتكلم دلوقتي؟ لو آه: نغمة بس، إلا لو خطر حقيقي
  final bool Function()? liveBusy;
  final _tts = FlutterTts()
    ..setLanguage('ar')
    ..setSpeechRate(0.6)
    ..awaitSpeakCompletion(true);
  final _tones = Tones();
  final _depth = Depth();
  final _stride = Stride();
  final _started = DateTime.now();
  StreamSubscription? _motion, _gravity;
  Timer? _power;
  (double, double, double)? _g;
  Interpreter? _model;
  bool _closed = false, _working = false, _depthTurn = true, _shrinkTried = false;
  bool _light = false, tutoring = false;
  // بمهلة قصوى، عشان لو الموبايل ما بلغش إن الكلام خلص، الراوي ما يفضلش ساكت للأبد
  DateTime _talkingUntil = DateTime(0);
  int _line = 0;
  DateTime _hinted = DateTime(0);

  /// صوت الموبايل شغال دلوقتي، فالراوي لازم يسكت
  bool get speaking => tutoring || DateTime.now().isBefore(_talkingUntil);
  DateTime _ran = DateTime(0), _warned = DateTime(0), _blindSaid = DateTime(0), _hold = DateTime(0);
  DateTime _tiltSaid = DateTime(0), _darkSaid = DateTime(0), _unsureSaid = DateTime(0), _criticalSaid = DateTime(0);
  DateTime? _tiltedSince;
  DateTime _moved = DateTime.now(), _said = DateTime(0), _alarmed = DateTime(0), _detected = DateTime(0);
  Ground _before = Ground.clear;
  int _blind = 0, _depthFrames = 0, _darkFrames = 0, _alarms = 0;
  int _streak = 0; // كام فريم ورا بعض بنفس الحكم الوحش
  String _lastLine = ''; // آخر قرار بالتفاصيل، بيتبعت مع "إنذار غلط"/"فوّت حاجة" 
  double _rate = 0.6;
  int _turn = 0; // الموبايل ملفوف إزاي في الإيد
  final _depthMs = <int>[];
  String _last = '';
  List<Track> _tracks = [];

  /// آخر مرة شفنا فيها كل فئة، عشان نطلب تأكيد فريمين
  Map<int, DateTime> _lastHit = {};

  /// وضع البيت: كل الأسماء بتتكلم. وضع الشارع: حاجات البيت بتسكت.
  /// ده فلتر كلام بس — كشف الأرض بنفس المعيار في الحالتين
  bool _home = false;

  void setHome(bool home) {
    if (_home == home) return;
    _home = home;
    note('MODE,${home ? 'HOME' : 'STREET'}');
  }

  /// مقاسات مدخلات/مخرجات موديل الكشف، بتتقري وقت التحميل
  List<List<int>> _outShapes = const [];
  int _inSize = 300;
  bool _detectLogged = false, _groundLogged = false;

  /// آخر اللي الحساسات شافته، بيتبعت لموديل السيرفر عشان الاتنين يشتغلوا سوا
  String facts = '';

  /// دوران الموبايل الحالي (0، 90، 180، 270) عشان باقي البث يعدّل الصورة بنفس الزاوية
  int get turn => _turn;

  bool get _still => DateTime.now().difference(_moved).inSeconds >= 2;
  double get _speed => _stride.speed(DateTime.now());
  bool get _dark => _darkFrames >= 3;
  double? get _pitch {
    final g = _g;
    return g == null ? null : pitchDown(g.$1, g.$2, g.$3);
  }

  /// تنبيه: نغمة وبعدها كلمة قصيرة.
  /// - `_hold` بيتحط للخطر الحقيقي (`danger: true`) بس، عشان رسائل البطارية/الضلمة/مش متأكد
  ///   ما تسكتش إنذار خطر حقيقي بعده.
  /// - الرسائل غير الخطرة ما بتقاطعش تنبيه خطر شغال حالياً ولا الراوي لو بيتكلم.
  Future<void> _alarm(String text, Tone tone, {bool danger = false}) async {
    final now = DateTime.now();
    if (!danger && now.isBefore(_hold)) {
      note('ALARM_HELD,$text');
      return;
    }
    // رسايل المساعدة (مش شايف، ميّل، ضلمة) ما تيجيش ورا بعض. البطارية والحرارة ليها نظامها
    if (!danger && text != 'بطارية' && text != 'سخن') {
      if (now.difference(_hinted).inSeconds < 7) {
        note('HINT_SKIPPED,$text');
        return;
      }
      _hinted = now;
    }
    if ((liveBusy?.call() ?? false) && !danger) {
      unawaited(_tones.play(tone));
      note('ALARM_TONE_ONLY,$text');
      return;
    }
    final allowed = onAlert(danger);
    if (!danger && !allowed) {
      unawaited(_tones.play(tone));
      note('ALARM_DEFERRED,$text');
      return;
    }
    if (danger) {
      _hold = now.add(const Duration(milliseconds: 2500));
    }
    final mine = ++_alarms;
    await _tts.stop();
    // الكلام ما يوقفش الكاميرا
    unawaited(_tones.play(tone).then((_) async {
      // لو جه تنبيه أحدث، القديم ما يتقالش فوقه
      if (!_closed && mine == _alarms) await _speak(text);
    }));
  }

  /// مفيش زاوية مطلوبة: بنتكلم بس لو الكاميرا باصة للسما أو لرجليه لمدة 4 ثواني
  String? _tilt() {
    final p = _pitch;
    final problem = p == null
        ? null
        : p > 75
            ? 'ارفع الموبايل'
            : p < -8 // أعلى من كده مش بيفضل أرض كفاية في الصورة لكشف الحفر
                ? 'ميّل لتحت'
                : null;
    if (problem == null) {
      _tiltedSince = null;
      return null;
    }
    _tiltedSince ??= DateTime.now();
    return DateTime.now().difference(_tiltedSince!).inMilliseconds >= 4000 ? problem : null;
  }

  /// عينة من إضاءة الصورة (أول جزء في NV21 هو النور)
  static int brightness(Uint8List bytes, int pixels) {
    var sum = 0, n = 0;
    for (var i = 0; i < pixels && i < bytes.length; i += 997) {
      sum += bytes[i];
      n++;
    }
    return n == 0 ? 0 : sum ~/ n;
  }

  /// حرارة أو بطارية: بنخفف، وعمرنا ما نقفل وهو في الشارع
  Future<void> _checkPower() async {
    final p = await readPower();
    if (p == null || _closed) return;
    final now = DateTime.now();
    if (!p.charging && p.battery <= 5 && now.difference(_criticalSaid).inSeconds >= 60) {
      _criticalSaid = now;
      note('POWER,CRITICAL,${p.battery}');
      await _alarm('بطارية', Tone.unsure);
    }
    final light = shouldLighten(p, _light);
    if (light == _light) return;
    _light = light;
    note('POWER,${light ? 'LIGHT' : 'NORMAL'},${p.battery},${p.celsius},${p.thermal}');
    if (!light) return;
    final hot = p.thermal >= 3 || p.celsius >= 43;
    await _alarm(hot ? 'سخن' : 'بطارية', Tone.unsure);
  }

  Future<void> _shrink(String why) async {
    if (_shrinkTried) return;
    _shrinkTried = true;
    final ok = await _depth.shrink();
    note('DEPTH_$why,${ok ? 'SWITCHED_192' : 'NO_192_MODEL'}');
    _depthMs.clear();
  }

  /// يقيس زمن فريم العمق الحقيقي، ولو المتوسط فوق 400 مللي ينزل لـ192
  Future<void> _measure(int ms) async {
    if (_depthFrames++ == 0) return; // أول فريم فيه تسخين ومش مقياس
    _depthMs.add(ms);
    if (_depthMs.length > 5) _depthMs.removeAt(0);
    final average = _depthMs.reduce((a, b) => a + b) ~/ _depthMs.length;
    if (_depthFrames % 20 == 2) note('DEPTH_MS,$ms,AVG,$average,SIZE,${_depth.size}');
    if (_depthMs.length == 5 && average > 400) await _shrink('SLOW');
  }

  Future<void> _ground(CameraImage image, int rotation) async {
    final clock = Stopwatch()..start();
    Ground now;
    try {
      now = await _depth.look(image, rotation);
    } catch (e) {
      now = Ground.unknown; // عطل في العمق = مش شايف، مش سكوت
      if (!_groundLogged) {
        _groundLogged = true;
        note('DEPTH_ERROR,$e');
      }
    }
    final ms = clock.elapsedMilliseconds;
    if (_closed || tutoring) return;
    final at = DateTime.now();
    // المسافة للحاجة اللي اتلقت، من الصف اللي خرج عن خط الأرض
    double? near;
    final row = _depth.lastRow;
    final pitch = _pitch;
    if (row != null && pitch != null) near = meters(row / 256, pitch, fovFor(_turn));
    // لو المسكة غلط، نقول السبب بدل "مش شايف الأرض"
    if (_tilt() == null) {
      final bad = now == Ground.drop || now == Ground.obstacle || now == Ground.step;
      // بنعدّ الأحكام الوحشة اللي ورا بعض. "مش متأكد" ما بتتحسبش
      _streak = bad ? _streak + 1 : 0;
      // بننبه بس لو الحاجة في النطاق القريب، مش في أي حتة في الصورة.
      // لو الحساس لسه ما بعتش الميل (pitch == null)، نعتمد على موقع الصف في أسفل الصورة بدل الصمت التام
      final band = max(2.5, leadDistance(_speed));
      final close = near != null ? near <= band : (row != null && row >= 165);
      _lastLine = 'GROUND,${now.name},M,${near?.toStringAsFixed(1) ?? '-'},BAND,${band.toStringAsFixed(1)},'
          'STREAK,$_streak,POWER,${_depth.power.toStringAsFixed(2)},PITCH,${pitch?.round() ?? '-'},'
          'SPEED,${_speed.toStringAsFixed(1)},DARK,${_dark ? 1 : 0}';
      // الحكم لازم يكون قوي. الواضح جداً فريمين كفاية، والباقي ٣. أكتر من كده بيكون وصل للحاجة
      final strong = _depth.power >= 1.5;
      final need = _depth.power >= 2 ? 2 : 3;
      if (bad && strong && _streak >= need && close && at.difference(_warned).inSeconds >= 4) {
        _warned = at;
        note(_lastLine);
        final (say, tone) = switch (now) {
          Ground.drop => ('اقف. حفرة أو نزلة قدامك', Tone.drop),
          Ground.step => (_depth.advice ?? 'اقف. عتبة أو سلمة قدامك', Tone.step),
          _ => (_depth.advice ?? 'اقف. عائق قدامك', Tone.obstacle),
        };
        await _alarm(say, tone, danger: true);
      } else if (now == Ground.unsure && _before == Ground.unsure && at.difference(_unsureSaid).inSeconds >= 8) {
        _unsureSaid = at;
        note(_lastLine);
        await _alarm('مش متأكد', Tone.unsure);
      }
      // السكوت ممكن يتفهم أمان، فلو الأرض مش باينة ٣ فريمات ورا بعض لازم نقول
      _blind = now == Ground.unknown ? _blind + 1 : 0;
      // الميل لازم يكون في المدى اللي الأرض بتبان فيه. بره المدى: "ميّل الموبايل" مش "مش شايف".
      // لو pitch == null ما ينفعش نفترض إنه مرفوع للسما ونقول "ارفع الموبايل"!
      final inBand = pitch != null && pitch >= -8 && pitch <= 55;
      if (pitch != null && !inBand && now == Ground.unknown && at.difference(_tiltSaid).inSeconds >= 8) {
        _tiltSaid = at;
        note('TILT_BAND,${pitch.round()}');
        await _alarm(pitch > 55 ? 'ارفع الموبايل' : 'ميّل لتحت', Tone.unsure);
      }
      if (_blind >= 3 && (pitch == null || inBand) && at.difference(_blindSaid).inSeconds >= 6) {
        _blindSaid = at;
        note('GROUND,unknown,M,${near?.toStringAsFixed(1) ?? '-'},STREAK,$_streak');
        await _alarm('مش شايف', Tone.unsure);
      }
      _before = now;
    } else {
      _blind = 0;
      _streak = 0;
      _before = Ground.clear;
    }
    if (_depth.ready) await _measure(ms);
  }

  /// فريم للعمق والفريم اللي بعده للكشف، عمرهم ما يشتغلوا على نفس الفريم
  Future<void> check(CameraImage image, int sensor) async {
    // الصورة بتتعدل حسب مسكة الإيد
    final rotation = (sensor - _turn + 360) % 360;
    final pitch = _pitch;
    _depth.groundFrom = pitch == null ? 130 : (horizonRow(pitch, fovFor(_turn)) + 20).clamp(130, 185);
    final gap = _light ? 500 : 200;
    if (_working || _closed || DateTime.now().difference(_ran).inMilliseconds < gap) return;
    _working = true;
    _ran = DateTime.now();
    try {
      final yPlane = image.planes.first;
      final dark = lumaBrightness(yPlane.bytes, image.width, image.height, bytesPerRow: yPlane.bytesPerRow) < 40;
      _darkFrames = dark ? _darkFrames + 1 : 0;
      // لو العمق ما اتحملش بعد 8 ثواني بنشغّله برضه، فيرجع "مش شايف" بدل السكوت
      final usable = _depth.ready || DateTime.now().difference(_started).inSeconds >= 8;
      final depth = usable && (_depthTurn || _model == null);
      _depthTurn = !depth;
      // الفريم بيتقرا قبل أي انتظار طويل
      if (depth) {
        await _ground(image, rotation);
      } else if (_model != null) {
        await _detect(_model!, image, rotation);
      }
      if (_light) await _shrink('LIGHT');
      await _warnView();
    } finally {
      _working = false;
    }
  }

  /// المسكة الغلط والضلمة
  Future<void> _warnView() async {
    if (_closed || tutoring) return;
    final now = DateTime.now();
    if (now.isBefore(_hold)) return; // ما نقطعش تنبيه الأرض
    final tilt = _tilt();
    if (tilt != null && now.difference(_tiltSaid).inSeconds >= 8) {
      _tiltSaid = now;
      note('TILT,${_pitch?.round()}');
      await _alarm(tilt, Tone.unsure);
    } else if (_dark && now.difference(_darkSaid).inSeconds >= 20) {
      _darkSaid = now;
      note('DARK');
      await _alarm('ضلمة', Tone.unsure);
    }
  }

  Future<void> _detect(Interpreter model, CameraImage image, int rotation) async {
    _detected = DateTime.now();
    try {
      // المقاسات من الموديل: أغلب نسخ EfficientDet بتطلّع 25 كشف، والكود كان مفروض عليه 20
      final shapes = _outShapes.length >= 4
          ? _outShapes
          : const [
              [1, 25, 4],
              [1, 25],
              [1, 25],
              [1]
            ];
      final outputs = <int, Object>{for (var i = 0; i < shapes.length; i++) i: _buffer(shapes[i])};
      model.runForMultipleInputs([uprightRgb(image, rotation, _inSize).reshape([1, _inSize, _inSize, 3])], outputs);
      final boxes = outputs[0] as List;
      final classes = outputs[1] as List;
      final scores = outputs[2] as List;
      final boxRow = boxes[0] as List;
      final classRow = classes[0] as List;
      final scoreRow = scores[0] as List;
      final count = min(classRow.length, min(scoreRow.length, boxRow.length));
      final seen = <(double, String, bool, String, String)>[];
      final tracks = <Track>[];
      final prevHits = _lastHit;
      final nextHits = <int, DateTime>{};
      final usedTracks = <int>{};
      String? coming;
      var comingPriority = -1;
      var comingTtc = double.infinity;
      final speed = _speed;
      // وأنت أسرع، "القريب" يبدأ من أبعد
      final lead = leadDistance(speed);
      final pitch = _pitch;
      final horizon = pitch == null ? 0.45 : horizonRow(pitch, fovFor(_turn)) / 256;
      for (var i = 0; i < count; i++) {
        final id = (classRow[i] as num).toInt();
        final name = cocoNames[id];
        final score = (scoreRow[i] as num).toDouble();
        // ٠.٧ وطالع، وفئات الشارع بس
        // وضع الشارع بيسكت على حاجات البيت؛ وضع البيت بيتكلم في كل حاجة
        if (name == null || !score.isFinite || (!_home && indoorOnly.contains(id)) || score < 0.7) continue;
        final box = boxRow[i] as List;
        final top = (box[0] as num).toDouble();
        final left = (box[1] as num).toDouble();
        final bottom = (box[2] as num).toDouble();
        final right = (box[3] as num).toDouble();
        if (!top.isFinite || !left.isFinite || !bottom.isFinite || !right.isFinite) continue;
        final x = (left + right) / 2;
        // كله فوق خط الأفق (سما/بلكونة) أو على حرف الصورة: مش في طريقك.
        // بنبص على أسفل البوكس: الإنسان والعربية راسهم دايماً فوق الأفق
        if (bottom < horizon || x < 0.12 || x > 0.88) continue;
        // بنسجّل الفئة للقطة الحالية، وبنقارن بلقطة الفريم اللي قبله بس
        // عشان جسمين من نفس الفئة في نفس الفريم ما يأكدوش بعض من أول لحظة
        nextHits[id] = _detected;
        final prev = prevHits[id];
        final confirmed = prev != null && _detected.difference(prev).inMilliseconds <= 1500;
        if (!confirmed) continue;
        final side = x < 0.35 ? 'على شمالك' : x > 0.65 ? 'على يمينك' : 'قدامك';
        // المسافة: أسفل البوكس + ميل الموبايل. لو أسفله بره الصورة يبقى قريب جداً
        final away =
            pitch == null || !onFloor.contains(id) || bottom >= 0.97 ? null : meters(bottom, pitch, fovFor(_turn));
        final boxH = max(0.0, bottom - top);
        final boxW = max(0.0, right - left);
        final size = sqrt(boxH * boxW);
        final near = bottom > 0.85 || boxH > 0.6 || (away != null && away <= lead);
        final how = away != null && away <= 8 * stepLength
            ? '، تقريباً ${stepsText(away)}'
            : near
                ? '، قريب'
                : '';
        final track = Track.next(_tracks, id, x, size, _detected, used: usedTracks);
        tracks.add(track);
        if (track.collides) {
          final priority = (vehicleIds.contains(id) ? 4 : personOrAnimalIds.contains(id) ? 2 : 0) +
              (side == 'قدامك' ? 1 : 0);
          final ttc = track.rate > 0 ? track.size / track.rate : double.infinity;
          if (priority > comingPriority || (priority == comingPriority && ttc < comingTtc)) {
            comingPriority = priority;
            comingTtc = ttc;
            coming = comingText(id, name, side, _still);
          }
        }
        final rank = (near ? 2.0 : 0.0) + (side == 'قدامك' ? 1.0 : 0.0) + boxH;
        final record = 'OBJ,$name,$side,${away?.toStringAsFixed(1) ?? '-'},${score.toStringAsFixed(2)}';
        seen.add((rank, '$name $side$how', near && side == 'قدامك', '$name $side', record));
      }
      _lastHit = nextHits;
      _tracks = tracks;
      if (_closed) return;
      facts = '${_home ? 'جوّه البيت' : 'في الشارع'}، ${seen.map((e) => e.$2).join('، ')}';
      if (coming != null && DateTime.now().difference(_alarmed).inSeconds >= 2) {
        _alarmed = DateTime.now();
        _last = coming;
        note('COMING,$coming,SPEED,${speed.toStringAsFixed(1)}');
        await _alarm(coming, Tone.car, danger: true);
        return;
      }
      if (tutoring) return;
      seen.sort((a, b) => b.$1.compareTo(a.$1));
      final urgent = seen.isNotEmpty && seen.first.$3;
      final text = seen.take(2).map((e) => e.$2).join('. ');
      // المقارنة من غير المسافة، عشان تغير خطوة ما يعيدش الكلام على طول
      final what = seen.isEmpty ? '' : seen.first.$4;
      final now = DateTime.now();
      final quietFor = now.difference(_said).inSeconds;
      final repeat = urgent && speed > 0.8 ? 3 : 5;
      if (now.isBefore(_hold)) return; // ما نقطعش تنبيه خطر شغال فعلياً (الرسائل غير الخطرة مش بتحط _hold)
      if (what != _last && quietFor >= 2 || quietFor >= repeat) {
        _last = what;
        for (final e in seen.take(2)) {
          note(e.$5);
        }
        // الوصف بالكلام شغل الراوي، إحنا هنا كلمة واحدة بس لو فيه خطر
        if (urgent) {
          _said = now;
          await _alarm('${seen.first.$4}، قريب', Tone.obstacle, danger: true);
        } else {
          note('SEEN,$text');
        }
      }
    } catch (e) {
      if (!_detectLogged) {
        _detectLogged = true;
        note('DETECT_ERROR,$e');
      }
      // فريم ضاع، اللي بعده جاي
    }
  }

  /// سجل التجربة: قرارات وأرقام ووقت بس، من غير صور ولا مكان
  static final log = <String>[];
  /// آخر قرار بالتفاصيل — بيتبعت مع أزرار التصحيح
  static String lastLine = '';

  static void note(String what) {
    if (log.length >= 2000) log.removeAt(0);
    log.add('${DateTime.now().toIso8601String().substring(11, 23)},$what');
    if (what.startsWith('GROUND') || what.startsWith('COMING')) lastLine = what;
  }

  /// بافر مخرجات على مقاس التنسور اللي الموديل عايزه
  static List<dynamic> _buffer(List<int> shape) =>
      List.filled(shape.fold(1, (a, b) => a * b), 0.0).reshape(shape);

  Future<void> announce(String text) => _speak(text);

  Future<void> _speak(String text) async {
    note('SAY,${text.replaceAll(',', '،')}');
    final rate = 0.6 + min(_speed, 1.5) * 0.12;
    if ((rate - _rate).abs() > 0.04) {
      _rate = rate;
      await _tts.setSpeechRate(rate);
    }
    final line = ++_line;
    _talkingUntil = DateTime.now().add(Duration(milliseconds: 1500 + 90 * text.length));
    try {
      await _tts.speak(text);
    } finally {
      if (line == _line) _talkingUntil = DateTime.now();
    }
  }

  /// تدريب أول مرة. بيرجع true لو خلص كله
  Future<bool> tutorial() async {
    if (tutoring) return false;
    tutoring = true;
    final started = _alarmed;
    const lines = <(String, Tone?)>[
      ('اقف مكانك لحد ما التدريب يخلص.', null),
      ('أنا مساعد بس، ومش بديل عن العصاية. ممكن أفوّت حاجة أو أغلط.', null),
      ('امسك الموبايل في إيدك أو علّقه على صدرك، بالطول أو بالعرض. المهم ضهر الموبايل لقدام وصوابعك بعيد عن الكاميرا.', null),
      ('النغمة دي معناها حفرة أو نزلة.', Tone.drop),
      ('دي معناها عائق.', Tone.obstacle),
      ('دي معناها عتبة أو سلمة.', Tone.step),
      ('الهزة المتكررة معناها حاجة جاية عليك.', Tone.car),
      ('ودي معناها مش متأكد أو مش شايف.', Tone.unsure),
      ('لو سكت، ده مش معناه إن مفيش خطر. خليك على العصاية.', null),
    ];
    var finished = true;
    for (final (text, tone) in lines) {
      if (_closed || !tutoring || _alarmed != started) {
        finished = false;
        break;
      }
      onAlert(true);
      await _speak(text);
      if (tone != null && !_closed && tutoring) await _tones.play(tone);
    }
    tutoring = false;
    return finished;
  }

  Future<void> stopTutorial() async {
    tutoring = false;
    await _tts.stop();
  }

  /// يحفظ آخر خريطة عمق لاختبار الانحدار (test/depth_test.dart)
  Future<String?> capture() async {
    final map = _depth.lastMap;
    if (map == null) return null;
    final values = Float32List.fromList([for (final row in map) ...row]);
    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/unlabeled_${DateTime.now().millisecondsSinceEpoch}.bin';
    await File(path).writeAsBytes(values.buffer.asUint8List());
    note('CAPTURE,${_depth.stats}');
    return path;
  }

  Future<void> close() async {
    _closed = true;
    tutoring = false;
    _power?.cancel();
    var waited = 0;
    while (_working && waited < 80) {
      await Future.delayed(const Duration(milliseconds: 50));
      waited++;
    }
    await _motion?.cancel();
    await _gravity?.cancel();
    await _tts.stop();
    await _tones.close();
    _model?.close();
    await _depth.close();
  }
}

/// فئات المركبات الأعلى أولوية في التحذير عند الاقتراب (مطابقة لـ labels.dart)
const vehicleIds = {1, 2, 3, 5, 6, 7};

/// أشخاص وحيوانات تتحرك في الطريق
const personOrAnimalIds = {0, 16, 17, 18, 19, 20};

/// أسماء مؤنثة بالعامية المصرية عشان صياغة "جاية/جاي" تطلع طبيعية
const _feminineIds = {1, 2, 7, 16, 20, 26, 27, 30, 32, 43, 46, 62, 63, 66, 81, 84, 85};

/// نص تحذير الاقتراب بنوع واتجاه الجسم بالعامية المصرية
String comingText(int id, String name, String side, bool still) {
  if (!still) return '$name $side، فاضل ثواني';
  final verb = _feminineIds.contains(id) ? 'جاية' : 'جاي';
  return '$name $verb $side';
}

/// حاجة بنتابعها بين اللقطات عشان نحسب فاضل كام ثانية على التلامس
class Track {
  Track(this.id, this.x, this.size, this.at, [this.rate = 0, this.age = 0, this.collides = false]);
  final int id, age;
  final double x, size, rate;
  final DateTime at;
  final bool collides;

  static Track next(
    List<Track> old,
    int id,
    double x,
    double size,
    DateTime now, {
    Set<int>? used,
  }) {
    Track? best;
    var bestIndex = -1;
    for (var i = 0; i < old.length; i++) {
      if (used != null && used.contains(i)) continue;
      final t = old[i];
      // أي تتبع قديم أكتر من ثانية ونص بيتلغي عشان جسم جديد ما يورّثش تاريخ جسم تاني
      if (now.difference(t.at).inMilliseconds > 1500) continue;
      if (t.id == id && (t.x - x).abs() < 0.2 && (best == null || (t.x - x).abs() < (best.x - x).abs())) {
        best = t;
        bestIndex = i;
      }
    }
    if (best == null) return Track(id, x, size, now);
    used?.add(bestIndex);
    final dt = max(now.difference(best.at).inMilliseconds / 1000, 0.05);
    final rawRate = (size - best.size) / dt;
    // في أول قياس سرعة (age == 0)، نبدأ بالسرعة الفعلية بدل ما نقسمها على 2
    final rate = best.age == 0 ? rawRate : 0.5 * best.rate + 0.5 * rawRate;
    final age = best.age + 1;
    // اللي بيبعد عن نص الصورة معدّي من جنبك، واللي ثابت في اتجاهه وبيكبر جاي عليك
    final passing = ((x - 0.5).abs() - (best.x - 0.5).abs()) / dt > 0.08;
    final hit = age >= 3 && rate > 0 && size / rate < 4 && !passing && size > 0.08;
    return Track(id, x, size, now, rate, age, hit);
  }
}
