import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import 'contacts.dart';
import 'distance.dart';
import 'frame_utils.dart';
import 'labels.dart';
import 'money.dart';
import 'ocr.dart';
import 'speaker.dart';
import 'tones.dart';

/// فريم واحد من الكاميرا، منسوخ ومتجمع بأمان قبل ما البافر يترجع للكاميرا
class Frame {
  Frame(this.bytes, this.width, this.height, this.rotation, {this.bytesPerRow});
  final Uint8List bytes;
  final int width, height, rotation;
  final int? bytesPerRow;
}

/// كشف الحاجات على صورة واحدة، بنفس موديل وضع المشي
class Detector {
  Interpreter? _model;
  List<List<int>> _out = const [];
  int size = 300;
  bool _closed = false;
  String? problem;

  bool get ready => _model != null;

  Future<void> load() async {
    try {
      final model = await Interpreter.fromAsset('assets/detect.tflite', options: InterpreterOptions()..threads = 4);
      if (_closed) {
        model.close();
        return;
      }
      _model = model;
      _out = [for (final t in model.getOutputTensors()) t.shape];
      final input = model.getInputTensor(0).shape;
      if (input.length >= 3) size = input[1];
      problem = null;
    } catch (e) {
      problem = 'تسمية الحاجات مش شغالة: $e';
    }
  }

  /// بيرجع اللي شافه مرتب: القدام والقريب الأول
  List<({String name, String side, double? away, bool near})> run(Uint8List rgb, double? pitch, int turn) {
    final model = _model;
    if (model == null || _closed) return const [];
    final shapes = _out.length >= 4
        ? _out
        : const [
            [1, 25, 4],
            [1, 25],
            [1, 25],
            [1]
          ];
    final outputs = <int, Object>{
      for (var i = 0; i < shapes.length; i++)
        i: List.filled(shapes[i].fold(1, (a, b) => a * b), 0.0).reshape(shapes[i])
    };
    model.runForMultipleInputs([rgb.reshape([1, size, size, 3])], outputs);
    if (outputs.length < 3) return const [];
    final boxes = outputs[0] as List, classes = outputs[1] as List, scores = outputs[2] as List;
    final boxRow = boxes[0] as List, classRow = classes[0] as List, scoreRow = scores[0] as List;
    final count = classRow.length < scoreRow.length
        ? (classRow.length < boxRow.length ? classRow.length : boxRow.length)
        : (scoreRow.length < boxRow.length ? scoreRow.length : boxRow.length);
    final found = <({String name, String side, double? away, bool near})>[];
    for (var i = 0; i < count; i++) {
      final id = (classRow[i] as num).toInt();
      final name = cocoNames[id];
      final score = (scoreRow[i] as num).toDouble();
      if (name == null || !score.isFinite || score < 0.45) continue;
      final box = boxRow[i] as List;
      final top = (box[0] as num).toDouble();
      final left = (box[1] as num).toDouble();
      final bottom = (box[2] as num).toDouble();
      final right = (box[3] as num).toDouble();
      if (!top.isFinite || !left.isFinite || !bottom.isFinite || !right.isFinite) continue;
      final x = (left + right) / 2;
      final side = x < 0.35 ? 'على شمالك' : x > 0.65 ? 'على يمينك' : 'قدامك';
      double? away;
      if (pitch != null && onFloor.contains(id) && bottom < 0.97) {
        away = meters(bottom, pitch, fovFor(turn));
      }
      final near = bottom > 0.85 || (bottom - top) > 0.6 || (away != null && away <= 1.8);
      found.add((name: name, side: side, away: away, near: near));
    }
    found.sort((a, b) {
      final ca = (a.side == 'قدامك' ? 2 : 0) + (a.near ? 2 : 0) + (a.away != null ? 1 : 0);
      final cb = (b.side == 'قدامك' ? 2 : 0) + (b.near ? 2 : 0) + (b.away != null ? 1 : 0);
      if (ca != cb) return cb.compareTo(ca);
      return (a.away ?? 99).compareTo(b.away ?? 99);
    });
    return found.take(4).toList();
  }

  Future<void> close() async {
    _closed = true;
    _model?.close();
    _model = null;
  }
}

/// فريم NV21 معدول → مربع RGB للموديلات مع احترام `bytesPerRow` والدوران
Uint8List squareFromNv21(Frame frame, int size) => nv21ToSquareRgb(
      frame.bytes,
      frame.width,
      frame.height,
      frame.rotation,
      size,
      bytesPerRow: frame.bytesPerRow,
    );

/// شاشة بتشتغل بالإيد من غير ما تقرا حاجة: أزرار كبيرة واضحة، وكل حاجة بتتقال
class SeePage extends StatefulWidget {
  const SeePage({super.key});

  @override
  State<SeePage> createState() => _SeePageState();
}

class _SeePageState extends State<SeePage> with WidgetsBindingObserver {
  final _speaker = Speaker();
  final _ocr = Ocr();
  final _money = MoneyReader();
  final _detector = Detector();

  CameraController? _camera;
  StreamSubscription? _gravity;
  (double, double, double)? _g;
  bool _busy = false;
  bool _torchOn = false;
  bool _closed = false;
  String _last = '';
  ContactCard? _card;
  bool _saidOcrProblem = false;
  Completer<Frame>? _waiting;
  int _sensorOrientation = 0;
  int _turn = 0;

  int _effectiveRotation(int turn) => (_sensorOrientation - turn + 360) % 360;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _gravity = accelerometerEventStream().listen((e) {
      final g = _g;
      final next = g == null
          ? (e.x, e.y, e.z)
          : (0.9 * g.$1 + 0.1 * e.x, 0.9 * g.$2 + 0.1 * e.y, 0.9 * g.$3 + 0.1 * e.z);
      _g = next;
      _turn = holdTurn(next.$1, next.$2, _turn);
    }, onError: (_) {});
    _start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      _safeTorchOff();
      final camera = _camera;
      if (camera != null && camera.value.isStreamingImages) {
        camera.stopImageStream().catchError((_) {});
      }
    }
  }

  Future<void> _safeTorchOff() async {
    final camera = _camera;
    if (!_torchOn || camera == null || !camera.value.isInitialized) return;
    try {
      await camera.setFlashMode(FlashMode.off);
    } catch (_) {}
    if (mounted && !_closed) {
      setState(() => _torchOn = false);
    } else {
      _torchOn = false;
    }
  }

  Future<void> _start() async {
    await _detector.load();
    if (_closed) return;
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) throw 'مفيش كاميرا على الجهاز';
      final back = cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cameras.first);
      _sensorOrientation = back.sensorOrientation;
      final camera = CameraController(back, ResolutionPreset.high,
          enableAudio: false, imageFormatGroup: ImageFormatGroup.nv21);
      await camera.initialize();
      if (!mounted || _closed) {
        await camera.dispose();
        return;
      }
      await camera.setFlashMode(FlashMode.off).catchError((_) {});
      _camera = camera;
    } catch (e) {
      await _speak('الكاميرا مش شغالة: $e', tone: Tone.unsure);
    }
    if (!mounted || _closed) return;
    setState(() {});
    await _speaker.say('قول إيه قدامي، أو اقرالي، أو فلوس، أو شغّل الكشاف', tone: Tone.unsure);
  }

  @override
  void dispose() {
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    _gravity?.cancel();
    final camera = _camera;
    _camera = null;
    if (camera != null) {
      if (_torchOn) {
        camera.setFlashMode(FlashMode.off).catchError((_) {});
      }
      camera.dispose();
    }
    _ocr.close();
    _detector.close();
    _speaker.close();
    super.dispose();
  }

  Future<void> _speak(String text, {Tone? tone}) async {
    if (mounted && !_closed) setState(() => _last = text);
    await _speaker.say(text, tone: tone);
  }

  /// فريمات من البث. البافر بيتجمع بأمان قبل ما يرجع للكاميرا، والدوران بيتعدل حسب مسكة الإيد
  Future<List<Frame>> _grab(int count, {Duration gap = const Duration(milliseconds: 250)}) async {
    final camera = _camera;
    if (camera == null || !camera.value.isInitialized) return const [];
    final frames = <Frame>[];
    try {
      if (!camera.value.isStreamingImages) {
        await camera.startImageStream((image) {
          final waiting = _waiting;
          if (waiting == null || waiting.isCompleted) return;
          final fb = FrameBuffer.fromCameraImage(image, _effectiveRotation(_turn));
          waiting.complete(Frame(fb.bytes, fb.width, fb.height, fb.rotation, bytesPerRow: fb.bytesPerRow));
        });
      }
      for (var i = 0; i < count; i++) {
        _waiting = Completer<Frame>();
        final frame = await _waiting!.future
            .timeout(const Duration(seconds: 3), onTimeout: () => throw 'الكاميرا ما بتبعتش صورة');
        frames.add(frame);
        if (i + 1 < count) await Future.delayed(gap);
      }
    } catch (e) {
      await _speak('$e', tone: Tone.unsure);
    } finally {
      _waiting = null;
      try {
        if (camera.value.isStreamingImages) await camera.stopImageStream();
      } catch (_) {}
    }
    return frames;
  }

  /// صورة واحدة عالية الدقة للعربي (تيسراكت بيقرا ملف)
  Future<String?> _photo() async {
    final camera = _camera;
    if (camera == null || !camera.value.isInitialized) return null;
    try {
      if (camera.value.isStreamingImages) await camera.stopImageStream();
      final file = await camera.takePicture();
      return file.path;
    } catch (e) {
      await _speak('ما قدرتش أصوّر: $e', tone: Tone.unsure);
      return null;
    }
  }

  /// ميل ودوران الموبايل دلوقتي من القراءة المنعّمة، عشان المسافة والصورة يطلعوا صح
  Future<(double?, int)> _hold() async {
    final g = _g;
    if (g != null) return (pitchDown(g.$1, g.$2, g.$3), _turn);
    try {
      final e = await accelerometerEventStream().first.timeout(const Duration(milliseconds: 500));
      final turn = holdTurn(e.x, e.y, _turn);
      _turn = turn;
      return (pitchDown(e.x, e.y, e.z), turn);
    } catch (_) {
      return (null, _turn);
    }
  }

  Future<void> _toggleTorch() async {
    final camera = _camera;
    if (camera == null || !camera.value.isInitialized) {
      await _speak('الكاميرا مش جاهزة لسه', tone: Tone.unsure);
      return;
    }
    final next = !_torchOn;
    try {
      await camera.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      if (mounted && !_closed) setState(() => _torchOn = next);
      await _speaker.say(next ? 'الكشاف اشتغل' : 'الكشاف اتطفى', tone: Tone.step);
    } catch (_) {
      if (mounted && !_closed) setState(() => _torchOn = false);
      await _speak('الكشاف مش متاح على الجهاز ده', tone: Tone.unsure);
    }
  }

  Future<void> _describe() async {
    if (_busy) return;
    setState(() => _busy = true);
    await _speaker.beep(Tone.step);
    try {
      if (!_detector.ready) {
        await _speak(_detector.problem ?? 'موديل تسمية الحاجات لسه مش جاهز', tone: Tone.unsure);
        return;
      }
      final frames = await _grab(1);
      if (frames.isEmpty) return;
      final (pitch, turn) = await _hold();
      final frame = frames.first;
      final upright = Frame(
        frame.bytes,
        frame.width,
        frame.height,
        _effectiveRotation(turn),
        bytesPerRow: frame.bytesPerRow,
      );
      final found = _detector.run(squareFromNv21(upright, _detector.size), pitch, turn);
      if (_detector.problem != null) {
        await _speak(_detector.problem!, tone: Tone.unsure);
        return;
      }
      if (found.isEmpty) {
        await _speak('مش شايف حاجة أعرفها. الموديل بيعرف ناس وعربيات وكراسي وحاجات زي كده بس', tone: Tone.unsure);
        return;
      }
      final parts = <String>[];
      for (final item in found) {
        final away = item.away;
        final how = away != null && away <= 8 * stepLength
            ? '، تقريباً ${stepsText(away)}'
            : item.near
                ? '، قريب'
                : '';
        parts.add('${item.name} ${item.side}$how');
      }
      await _speak(parts.join('. '), tone: Tone.step);
    } finally {
      if (mounted && !_closed) setState(() => _busy = false);
    }
  }

  Future<void> _readAloud() async {
    if (_busy) return;
    setState(() => _busy = true);
    _card = null;
    await _speaker.beep(Tone.step);
    try {
      final path = await _photo();
      if (path == null) return;
      final read = await _ocr.file(path);
      String? note;
      if (_ocr.problem != null && !_saidOcrProblem) {
        _saidOcrProblem = true;
        note = _ocr.problem!;
      }
      if (!read.any) {
        final msg = note != null
            ? '$note. مش شايف كلام. قرّب الكلام من الكاميرا وفي نور أو شغّل الكشاف'
            : 'مش شايف كلام. قرّب الكلام من الكاميرا وفي نور أو شغّل الكشاف';
        await _speak(msg, tone: Tone.unsure);
        return;
      }
      // كارت؟ فيه تليفون أو إيميل
      final card = parseCard(read);
      if (card != null && card.hasContact) {
        _card = card;
        if (mounted && !_closed) setState(() {});
        final prefix = note != null ? '$note. ' : '';
        await _speak('${prefix}ده كارت. ${card.spoken}. تحب أحفظه في جهات الاتصال؟', tone: Tone.step);
        return;
      }
      // بنستخدم spokenText() عشان النص العربي ما يترميش أبداً لو ML Kit لقى رقم أو حرف لاتيني
      final text = read.spokenText(maxLatinLines: 6, maxArabicLines: 20);
      final spoken = note != null ? '$note. $text' : text;
      await _speak(spoken, tone: Tone.step);
    } catch (e) {
      await _speak('ما قدرتش أقرا: $e', tone: Tone.unsure);
    } finally {
      if (mounted && !_closed) setState(() => _busy = false);
    }
  }

  Future<void> _moneyMode() async {
    if (_busy) return;
    setState(() => _busy = true);
    await _speaker.beep(Tone.step);
    try {
      // فريمين ورا بعض: الرقم لازم يتقري زي ما هو في الاتنين
      final frames = await _grab(2);
      if (frames.length < 2) {
        await _speak('ما قدرتش أصوّر مرتين. جرّب تاني', tone: Tone.unsure);
        return;
      }
      final texts = <String>[];
      for (final frame in frames) {
        final read = await _ocr.frame(
          frame.bytes,
          frame.width,
          frame.height,
          frame.rotation,
          bytesPerRow: frame.bytesPerRow,
        );
        texts.add(read.all);
      }
      final first = frames.first;
      final result = _money.decide(
        texts,
        _money.stats(first.bytes, first.width, first.height, bytesPerRow: first.bytesPerRow),
      );
      await _speak(result.say, tone: result.confident ? Tone.step : Tone.unsure);
    } catch (e) {
      await _speak('ما قدرتش أقرا الورقة: $e', tone: Tone.unsure);
    } finally {
      if (mounted && !_closed) setState(() => _busy = false);
    }
  }

  Future<void> _coins() async {
    await _speak(coinsLine, tone: Tone.unsure);
  }

  Future<void> _save() async {
    final card = _card;
    if (card == null) return;
    setState(() => _busy = true);
    final result = await saveCard(card);
    if (mounted && !_closed) {
      setState(() {
        _busy = false;
        _card = null;
      });
    }
    await _speak(result, tone: result.contains('اتحفظ') ? Tone.step : Tone.unsure);
  }

  Widget _big(
    String label,
    IconData icon,
    VoidCallback onTap, {
    Color? colour,
    String? hint,
    bool? toggled,
    bool allowWhileBusy = false,
  }) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Semantics(
          hint: hint,
          toggled: toggled,
          child: SizedBox(
            height: 92,
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: colour,
                foregroundColor: Colors.white,
                textStyle: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
              ),
              onPressed: (_busy && !allowWhileBusy) ? null : onTap,
              icon: ExcludeSemantics(child: Icon(icon, size: 32)),
              label: Text(label),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('بص'),
        actions: [
          IconButton(
            tooltip: 'وقف الكلام',
            iconSize: 30,
            onPressed: () => _speaker.stop(),
            icon: const Icon(Icons.volume_off),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_busy)
              Semantics(
                label: 'جاري الفحص',
                child: const LinearProgressIndicator(minHeight: 6),
              ),
            _big('إيه قدامي؟', Icons.visibility, _describe, hint: 'يوصف الحاجات اللي قدام الكاميرا'),
            _big('اقرالي', Icons.menu_book, _readAloud, hint: 'يقرأ الكلام العربي والإنجليزي والأرقام من الصورة'),
            _big('فلوس', Icons.payments, _moneyMode, hint: 'يتعرف على فئة الورقة النقدية'),
            _big(
              _torchOn ? 'اطفي الكشاف' : 'شغّل الكشاف',
              _torchOn ? Icons.flashlight_on : Icons.flashlight_off,
              _toggleTorch,
              colour: _torchOn ? Colors.amber.shade800 : Colors.blueGrey.shade700,
              toggled: _torchOn,
              hint: 'ينوّر عشان القراءة والفلوس في الضلمة',
              allowWhileBusy: true,
            ),
            if (!coinsSupported)
              _big('عملات معدنية', Icons.monetization_on, _coins,
                  colour: Colors.grey.shade700, hint: 'مش مدعومة حالياً'),
            if (_card != null) ...[
              _big('احفظ الكارت', Icons.person_add, _save,
                  colour: Colors.teal.shade700, hint: 'يحفظ بيانات الكارت في جهات الاتصال'),
              _big('بلاش', Icons.close, () {
                setState(() => _card = null);
                _speak('ما حفظتش', tone: Tone.unsure);
              }, colour: Colors.grey.shade700, hint: 'يلغي حفظ الكارت'),
            ],
            const SizedBox(height: 12),
            if (_last.isNotEmpty)
              Semantics(
                button: true,
                label: 'آخر نتيجة: $_last',
                hint: 'دوس عشان تتقال تاني',
                child: Material(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => _speaker.say(_last),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        _last,
                        style: TextStyle(fontSize: 22, height: 1.5, color: colors.onSurface),
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 10),
            Text(
              'ده مساعد بس. مش بديل عن العصاية، وممكن يفوّت حاجة.',
              style: TextStyle(fontSize: 15, color: colors.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
