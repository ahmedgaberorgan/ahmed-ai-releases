import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'reflex.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'extra.dart' show montage;
import 'premium.dart' show premium;
import 'package:url_launcher/url_launcher.dart';
import 'package:share_plus/share_plus.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:record/record.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'ai.dart';
import 'api.dart';
import 'distance.dart' show holdTurn;
import 'frame_utils.dart';
import 'reminder.dart';
import 'theme.dart';

String liveExtra = '';

const _briefs = {
  'walk': '[وضع المشي] المستخدم كفيف وماشي، والكاميرا قدامه. كل رد جملة واحدة قصيرة: لو فيه حاجة قول هي إيه وفين '
      'وإيه اللي يعمله، زي "اقف، حفرة قدامك" أو "عمود على يمينك، جسّ بالعصاية". لو مش ظاهر لك خطر قول "مش شايف خطر" بس. '
      'ممنوع تماماً تقول إن الطريق فاضي أو آمن، أو تقوله "امشي" أو "عدّي": صورتك متأخرة ومش شايف كل حاجة. '
      'لو الصورة ضلمة أو مهزوزة قول "مش شايف، اقف". ابدأ بتنبيه إنك مساعد بس ومش بديل عن العصاية.',
  'find': '[وضع البحث] المستخدم ممكن يكون كفيف. اسأله بيدوّر على إيه، ووجّهه يلف الكاميرا ببطء يمين وشمال وفوق وتحت. '
      'لما تشوف الحاجة قول مكانها بالنسبة له وقرّبه خطوة خطوة. ما تخمنش.',
};

// الأحدث والأكثر استقراراً أولاً (gemini-live-1)، مع بدائل تلقائية لو مش متاح لحسابك
const liveModels = ['gemini-live-1', 'gemini-4-live', 'gemini-3.8-live'];
const chunk = 2400; // عُشر ثانية على 24kHz

const personas = {
  'مساعد': 'أنت مساعد ودود. اتكلم باللهجة المصرية وردودك قصيرة وطبيعية.',
  'مدرّس إنجليزي': 'You are a patient English teacher. Speak simple English, correct mistakes gently, explain in Egyptian Arabic when asked.',
  'مقابلة شغل': 'اعمل معايا مقابلة شغل تدريبية بالمصري. اسأل سؤال واحد في المرة وقيّم إجابتي باختصار وبصراحة.',
  'مترجم فوري': 'أنت مترجم فوري: اللي يتقال بالعربي قوله بالإنجليزي، والعكس. من غير أي كلام زيادة.',
};

class LivePage extends StatefulWidget {
  const LivePage({super.key, this.opener, this.assist});
  final String? assist; // 'walk' أو 'find'
  final String? opener; // لو موجود، المساعد هو اللي بيبدأ الكلام
  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  final recorder = AudioRecorder();
  final log = <Msg>[];
  final queue = Queue<List<int>>();
  WebSocket? ws;
  StreamSubscription<Uint8List>? mic;
  StreamSubscription? _gravity;
  (double, double, double)? _g;
  int _turn = 0;
  String persona = personas.keys.first;
  String status = 'بيتصل...', you = '', ai = '';
  bool ready = false, idle = true, muted = false, headphones = false, turnOpen = false, skip = false, closed = false;
  bool connecting = false, awaitingCheck = false, _torchOn = false;
  final _level = ValueNotifier<double>(0);
  CameraController? camera;
  Timer? frames;
  bool shooting = false, togglingCamera = false;
  int session = 0; // عشان نتجاهل أي رد من اتصال قديم
  int _assistGen = 0; // عشان التبديل السريع بين الأوضاع ما يسيبش Reflex أو Timer شغالين

  @override
  void initState() {
    super.initState();
    _gravity = accelerometerEventStream().listen((e) {
      final g = _g;
      final next = g == null
          ? (e.x, e.y, e.z)
          : (0.9 * g.$1 + 0.1 * e.x, 0.9 * g.$2 + 0.1 * e.y, 0.9 * g.$3 + 0.1 * e.z);
      _g = next;
      _turn = holdTurn(next.$1, next.$2, _turn);
    }, onError: (_) {});
    start();
    if (widget.assist != null) setAssist(widget.assist);
    unawaited(loadMode());
  }

  /// وضع الكلام في المشي: الشارع افتراضي، والبيت لو المستخدم اختاره قبل كده.
  /// ده بيغيّر الأسماء اللي بتتقال بس، مش حساسية الكشف
  bool walkHome = false;

  Future<void> loadMode() async {
    final saved = await storage.read(key: 'walkMode');
    if (closed || !mounted) return;
    final home = saved == 'home';
    if (home == walkHome) return;
    setState(() => walkHome = home);
    reflex?.setHome(home);
  }

  Future<void> setMode(bool home) async {
    if (walkHome == home) return;
    setState(() => walkHome = home);
    reflex?.setHome(home);
    await storage.write(key: 'walkMode', value: home ? 'home' : 'street');
    Reflex.note('MODE_BUTTON,${home ? 'HOME' : 'STREET'}');
  }

  /// زر كبير للوضع، عشان اللي ماشي يلاقيه بإيده من غير ما يشوف
  Widget _modeButton(String label, IconData icon, bool on, VoidCallback tap) {
    final style = TextStyle(fontSize: 20, fontWeight: on ? FontWeight.bold : FontWeight.normal);
    return Semantics(
      toggled: on,
      child: SizedBox(
        height: 64,
        child: on
            ? FilledButton.icon(
                onPressed: tap,
                icon: ExcludeSemantics(child: Icon(icon, size: 26)),
                label: Text(label, style: style),
              )
            : OutlinedButton.icon(
                onPressed: tap,
                icon: ExcludeSemantics(child: Icon(icon, size: 26)),
                label: Text(label, style: style),
              ),
      ),
    );
  }

  String? assist;
  Timer? guard;
  bool briefed = false, reconnecting = false, toldOffline = false;
  String? _askedFacts;
  DateTime heard = DateTime.now(), seen = DateTime.now(), asked = DateTime.now(), _brokenSaid = DateTime(0);

  void _safeSend(Map<String, Object?> payload) {
    final s = ws;
    if (s == null || closed) return;
    try {
      s.add(jsonEncode(payload));
    } catch (_) {}
  }

  void sendText(String text) => _safeSend({
        'realtimeInput': {'text': text}
      });

  void _announce(String text) {
    if (!mounted || closed) return;
    try {
      SemanticsService.sendAnnouncement(View.of(context), text, TextDirection.rtl);
    } catch (_) {}
  }

  Future<void> setAssist(String? mode) async {
    if (closed || !mounted) return;
    final gen = ++_assistGen;
    final wasAssist = assist;
    guard?.cancel();
    assist = _briefs.containsKey(mode) ? mode : null;
    briefed = false;
    awaitingCheck = false;
    toldOffline = false;
    final oldReflex = reflex;
    reflex = null;
    await oldReflex?.close();
    if (closed || !mounted || gen != _assistGen) return;
    final r = assist == 'walk'
        ? Reflex(
            onAlert: (urgent) {
              final speakingNow = !idle || turnOpen;
              // الخطر بيوقف اللي شغال الأول، ما بيتكلمش فوقه
              if (urgent) {
                queue.clear();
                idle = true;
                turnOpen = false;
                skip = true;
                awaitingCheck = false;
                flushTurn();
                update(() {});
              }
              if (!urgent && speakingNow) return false;
              quiet = DateTime.now().add(const Duration(seconds: 2));
              return true;
            },
            // الراوي بيتكلم؟ ساعتها الرفلكس ينغم بس، إلا لو خطر
            liveBusy: () => !idle || turnOpen,
          )
        : null;
    if (closed || !mounted || gen != _assistGen) {
      await r?.close();
      return;
    }
    reflex = r;
    if (r != null) {
      r.setHome(walkHome);
      unawaited(firstRun(r));
    }
    if (assist == null) {
      await WakelockPlus.disable();
      if (wasAssist != null) sendText('[انتهى وضع المساعدة] ارجع للكلام العادي.');
      update(() {});
      return;
    }
    await WakelockPlus.enable(); // الشاشة لو طفت الكاميرا بتقف
    if (closed || !mounted || gen != _assistGen) return;
    if (screenFrames != null) await stopScreen();
    if (closed || !mounted || gen != _assistGen) return;
    if (camera == null) await toggleCamera();
    if (closed || !mounted || gen != _assistGen) return;
    heard = seen = DateTime.now();
    guard = Timer.periodic(const Duration(seconds: 1), (_) => watch());
    update(() {});
  }

  /// تدريب صوتي أول مرة يفتح وضع المشي
  Future<void> firstRun(Reflex r, {bool again = false}) async {
    if (!again && await storage.read(key: 'walkTutorial') != null) return;
    if (closed || reflex != r) return;
    final done = r.tutorial();
    update(() {});
    if (await done) await storage.write(key: 'walkTutorial', value: 'done');
    update(() {});
  }

  /// يشارك خريطة العمق الأخيرة. غيّر أول الاسم للنتيجة الصح قبل ما تضيفها للاختبار
  Future<void> captureCase() async {
    final path = await reflex?.capture();
    if (path != null) await SharePlus.instance.share(ShareParams(files: [XFile(path)]));
  }

  /// قلب الأمان: السكوت ممكن يتفهم إن الطريق فاضي، فأي عطل لازم المستخدم يحس بيه
  Future<void> watch() async {
    if (closed || assist == null) return;
    final now = DateTime.now();
    final speaking = !idle || turnOpen;
    final offline = ws == null || !ready;
    if (camera == null && !togglingCamera) await toggleCamera(); // الطبقة المحلية شغالة من غير نت
    if (closed || assist == null) return;
    final broken = camera == null || now.difference(seen).inSeconds >= 4;
    final brokenMsg = assist == 'walk' ? 'المساعدة وقفت. اقف مكانك' : 'الكاميرا وقفت';
    if (broken) {
      HapticFeedback.vibrate();
      SystemSound.play(SystemSoundType.alert);
      if (now.difference(_brokenSaid).inSeconds >= 4) {
        _brokenSaid = now;
        // صوت واحد بس: صوت التطبيق لو موجود، وإلا قارئ الشاشة
        final r = reflex;
        r != null ? r.announce(brokenMsg) : _announce(brokenMsg);
      }
      update(() => status = brokenMsg);
    } else if (offline) {
      if (!toldOffline && !connecting) {
        toldOffline = true;
        HapticFeedback.heavyImpact();
        if (assist == 'walk') {
          reflex?.announce('النت وقع. التنبيه اللي على الموبايل بس شغال');
        } else {
          _announce('النت وقع، مش شايف دلوقتي');
        }
      }
    } else if (status == 'المساعدة وقفت. اقف مكانك' || status == 'الكاميرا وقفت') {
      update(() => status = '');
    }
    if (!offline && toldOffline) {
      toldOffline = false;
      if (assist == 'walk') reflex?.announce('النت رجع');
    }
    if (reconnecting) return;
    reconnecting = true;
    try {
      if (ws == null) {
        briefed = false;
        awaitingCheck = false;
        // ما نقطعش محاولة اتصال لسه شغالة
        if (!connecting && now.difference(asked).inSeconds >= 6) {
          asked = now;
          await hangUp();
          await start();
        }
      } else if (ready && !(reflex?.tutoring ?? false)) {
        if (camera == null && !togglingCamera) await toggleCamera();
        if (!briefed) {
          briefed = true;
          asked = heard = now;
          sendText(_briefs[assist]!);
        } else if (assist == 'walk' &&
            !speaking &&
            !(reflex?.speaking ?? false) &&
            // لو الحساسات شافت حاجة جديدة نسأل بسرعة، ولو مفيش جديد كل 5 ثواني كفاية
            now.difference(asked).inSeconds >= (reflex?.facts != _askedFacts ? 2 : 5) &&
            (!awaitingCheck || now.difference(asked).inSeconds >= 5)) {
          _askedFacts = reflex?.facts;
          asked = now;
          awaitingCheck = true;
          sendText('[فحص] حساسات الموبايل شايفة: ${reflex?.facts ?? ''}. بص على آخر صورة. ردك تعليمة واحدة: '
              'لو مش شايف خطر قول "مش شايف خطر" ومتقولش "امشي". لو فيه حاجة قول هي إيه وفين واللي يعمله. '
              'ممنوع أي تأكيد فاضي زي "مكمل معاك" أو "تمام" أو "شغال".');
        }
      }
    } finally {
      reconnecting = false;
    }
  }

  void update(VoidCallback f) {
    if (mounted && !closed) setState(f);
  }

  String? _resume; // مكان المكالمة عشان نكمل منه
  DateTime _connected = DateTime(0);

  /// الخط قطع لوحده بعد مكالمة شغالة: نرجع نتصل من غير ما المستخدم يعمل حاجة
  Future<void> reconnect() async {
    await recorder.stop().catchError((_) => null);
    if (closed) return;
    await start();
    // لو مكان المكالمة القديم اترفض، نبدأ من جديد
    if (ws == null && !closed && _resume != null) {
      _resume = null;
      await start();
    }
    if (ws == null && !closed && assist == null) {
      await stopScreen();
      await stopCamera();
    }
  }

  Future<void> start() async {
    final mine = ++session;
    connecting = true;
    try {
      update(() => status = 'بيتصل...');
      if (!await recorder.hasPermission()) throw 'اسمح باستخدام الميكروفون';
      await FlutterPcmSound.setup(sampleRate: 24000, channelCount: 1);
      await FlutterPcmSound.setFeedThreshold(chunk);
      FlutterPcmSound.setFeedCallback(onFeed);
      final key = await keyOf('Gemini');
      for (final model in liveModels) {
        if (await connect(model, key, mine)) return;
        if (mine != session || closed) return;
      }
      throw 'مقدرتش أتصل. راجع الإنترنت، أو يمكن الحصة المجانية خلصت';
    } catch (e) {
      if (mine == session) update(() => status = '$e');
    } finally {
      if (mine == session) connecting = false;
    }
  }

  Future<bool> connect(String model, String key, int mine) async {
    final done = Completer<bool>();
    WebSocket socket;
    try {
      socket = await WebSocket.connect('wss://generativelanguage.googleapis.com/ws/'
              'google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=${Uri.encodeQueryComponent(key)}')
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      return false; // رسالة الخطأ الأصلية فيها المفتاح، فمش بنعرضها
    }
    if (mine != session || closed) {
      socket.close();
      return true;
    }
    socket.listen(
      (data) {
        if (mine != session || closed) return;
        final dynamic decoded;
        try {
          decoded = jsonDecode(data is String ? data : utf8.decode(data as List<int>, allowMalformed: true));
        } catch (_) {
          return;
        }
        if (decoded is! Map) return;
        final m = decoded;
        if (m.containsKey('setupComplete')) {
          ws = socket;
          _connected = DateTime.now();
          if (!done.isCompleted) done.complete(true);
          if (widget.opener != null) {
            socket.add(jsonEncode({
              'realtimeInput': {'text': widget.opener}
            }));
          }
          listenMic(mine).catchError((_) {
            if (mine == session) update(() => status = 'مقدرتش أشغّل الميكروفون. اقفل المكالمة وجرّب تاني');
          });
        }
        final update_ = m['sessionResumptionUpdate'];
        if (update_?['resumable'] == true) _resume = update_['newHandle'] as String?;
        final c = m['serverContent'];
        if (c is Map) onContent(c);
        if (m['toolCall'] is Map) onTool(m['toolCall'] as Map);
      },
      onError: (_) {},
      onDone: () {
        if (!done.isCompleted) {
          done.complete(false);
        } else if (mine == session) {
          ready = false;
          mic?.cancel();
          flushTurn();
          ws = null;
          queue.clear();
          idle = true;
          turnOpen = skip = false;
          _level.value = 0;
          // مكالمة كانت شغالة أكتر من 20 ثانية تستاهل إعادة اتصال؛ الأقصر غالباً حصة أو مفتاح
          if (assist == null && DateTime.now().difference(_connected).inSeconds > 20) {
            update(() => status = 'الخط قطع، بنرجع نتصل...');
            reconnect();
          } else {
            // المكالمة قطعت: لازم الشاشة والكاميرا يقفلوا
            stopScreen();
            if (assist == null) stopCamera();
            recorder.stop().catchError((_) => null);
            update(() => status = 'المكالمة انتهت. دوس على الدايرة تتصل تاني');
          }
        }
      },
    );
    final sysText = [
      personas[persona]!,
      if (liveExtra.trim().isNotEmpty) liveExtra.trim(),
      'الوقت دلوقتي: ${DateTime.now()}',
    ].join('\n');
    socket.add(jsonEncode({
      'setup': {
        'model': 'models/$model',
        'generationConfig': {
          'responseModalities': ['AUDIO']
        },
        'systemInstruction': {
          'parts': [
            {'text': sysText}
          ]
        },
        'contextWindowCompression': {'slidingWindow': {}},
        'sessionResumption': {if (_resume != null) 'handle': _resume},
        if (model == 'gemini-live-1' || model == 'gemini-3.8-live')
          'realtimeInputConfig': {
            'automaticActivityDetection': {'silenceDurationMs': 500}
          },
        'tools': [
          {
            'functionDeclarations': [
              {'name': 'edit_video', 'description': 'يخلي المستخدم يختار فيديو ويشيل منه السكتات'},
              {
                'name': 'open_link',
                'description': 'يفتح موقع أو تطبيق برابط https لما المستخدم يطلب',
                'parameters': {'type': 'OBJECT', 'properties': {'url': {'type': 'STRING'}}, 'required': ['url']}
              },
              reminderTool,
              {
                'name': 'navigate_to',
                'description': 'يفتح خرائط جوجل بتوجيه مشي لما المستخدم يقول وديني مكان',
                'parameters': {'type': 'OBJECT', 'properties': {'place': {'type': 'STRING'}}, 'required': ['place']}
              },
              {
                'name': 'set_vision_mode',
                'description': 'walk لما المستخدم يقول ساعدني وأنا ماشي، find لما يسأل فين حاجة، off عشان يقف',
                'parameters': {'type': 'OBJECT', 'properties': {'mode': {'type': 'STRING'}}, 'required': ['mode']}
              }
            ]
          }
        ],
        'inputAudioTranscription': {},
        'outputAudioTranscription': {},
      }
    }));
    return done.future.timeout(const Duration(seconds: 8), onTimeout: () {
      socket.close();
      return false;
    });
  }

  Future<void> listenMic(int mine) async {
    final stream = await recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits, sampleRate: 16000, numChannels: 1, echoCancel: true, noiseSuppress: true));
    if (mine != session || closed) return;
    update(() {
      ready = true;
      status = '';
    });
    mic = stream.listen((bytes) {
      // من غير سماعة بنقفل المايك وهو بيتكلم عشان ما يسمعش نفسه
      final blocked = muted || (!idle && !headphones) || (!headphones && DateTime.now().isBefore(quiet));
      final data = ByteData.sublistView(bytes);
      var sum = 0.0;
      for (var i = 0; i + 1 < bytes.length; i += 2) {
        final s = data.getInt16(i, Endian.little) / 32768;
        sum += s * s;
      }
      if (!blocked && !closed) _level.value = min(1.0, sqrt(sum / max(1, bytes.length ~/ 2)) * 6);
      _safeSend({
        'realtimeInput': {
          'audio': {'mimeType': 'audio/pcm;rate=16000', 'data': base64Encode(blocked ? Uint8List(bytes.length) : bytes)}
        }
      });
    });
  }

  // عين المساعد: صورة من الكاميرا كل ثانية
  static const screen = MethodChannel('screen');
  Timer? screenFrames;
  Uint8List? previous;
  bool changed = false;
  DateTime nudged = DateTime.now();

  /// تنفيذ طلب التذكير والأدوات اللي بتيجي بالصوت
  Future<void> onTool(Map call) async {
    final rest = [];
    for (final f in call['functionCalls'] ?? []) {
      if (f['name'] == 'navigate_to') {
        final rawPlace = '${f['args']?['place'] ?? ''}'.trim();
        String result;
        if (rawPlace.isEmpty) {
          result = 'محتاج اسم المكان عشان أفتح الخرائط';
        } else {
          final place = Uri.encodeComponent(rawPlace);
          result = 'الخرائط فتحت. قول للمستخدم يرجع للتطبيق ده، وصوت الخرائط هيفضل شغال';
          try {
            if (!await launchUrl(Uri.parse('google.navigation:q=$place&mode=w'), mode: LaunchMode.externalApplication)) {
              result = 'مقدرتش أفتح الخرائط';
            }
          } catch (_) {
            result = 'مقدرتش أفتح الخرائط';
          }
        }
        _safeSend({
          'toolResponse': {
            'functionResponses': [{'id': f['id'], 'name': f['name'], 'response': {'result': result}}]
          }
        });
        continue;
      }
      if (f['name'] != 'set_vision_mode') {
        rest.add(f);
        continue;
      }
      _safeSend({
        'toolResponse': {
          'functionResponses': [{'id': f['id'], 'name': f['name'], 'response': {'result': 'تم'}}]
        }
      });
      await setAssist('${f['args']?['mode']}');
    }
    if (rest.isNotEmpty) await onOtherTool({'functionCalls': rest});
  }

  Future<void> onOtherTool(Map call) async {
    for (final f in call['functionCalls'] ?? []) {
      var result = 'تم';
      try {
        final a = f['args'] ?? {};
        if (f['name'] == 'open_link') {
          final url = Uri.parse('${a['url'] ?? ''}');
          // تأكيد من المستخدم: محتوى الشاشة ممكن يحاول يخدع المساعد
          final ok = url.scheme == 'https' &&
              url.host.isNotEmpty &&
              mounted &&
              await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text('أفتح $url ؟'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
                        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('افتح')),
                      ],
                    ),
                  ) == true;
          if (ok) {
            await launchUrl(url, mode: LaunchMode.externalApplication);
          } else {
            result = 'المستخدم رفض';
          }
        } else if (f['name'] == 'edit_video') {
          final video = premium.value ? await ImagePicker().pickVideo(source: ImageSource.gallery) : null;
          if (video == null) {
            result = 'متمش: محتاج اشتراك أو مفيش فيديو';
          } else {
            await SharePlus.instance.share(ShareParams(files: [XFile(await montage(video.path, ''))]));
          }
        } else if (f['name'] == 'set_reminder') {
          result = await runReminder(a);
        } else {
          result = 'أداة غير معروفة';
        }
      } catch (e) {
        result = 'فشل: $e';
      }
      _safeSend({
        'toolResponse': {
          'functionResponses': [{'id': f['id'], 'name': f['name'], 'response': {'result': result}}]
        }
      });
    }
  }

  Future<void> toggleScreen() async {
    if (screenFrames != null) return stopScreen();
    if (ws == null) return;
    try {
      if (camera != null) await stopCamera();
      if (await screen.invokeMethod<bool>('start') != true) return;
      screenFrames = Timer.periodic(const Duration(seconds: 1), (_) async {
        if (await screen.invokeMethod<bool>('running') != true) return stopScreen();
        final bytes = await screen.invokeMethod<Uint8List>('frame');
        if (bytes == null) return;
        final still = listEquals(bytes, previous);
        previous = bytes;
        _safeSend({
          'realtimeInput': {
            'video': {'mimeType': 'image/jpeg', 'data': base64Encode(bytes)}
          }
        });
        // الشاشة اتغيرت وبعدين ثبتت: نطلب منه يوجّه من غير ما المستخدم يتكلم
        if (!still) changed = true;
        if (still && changed && queue.isEmpty && DateTime.now().difference(nudged).inSeconds >= 4) {
          changed = false;
          nudged = DateTime.now();
          _safeSend({
            'realtimeInput': {'text': '[تحديث تلقائي] الشاشة اتغيرت. لو بتدلني على حاجة قول الخطوة الجاية في جملة قصيرة جداً.'}
          });
        }
      });
      update(() {});
    } catch (e) {
      if (mounted) toast(context, e);
    }
  }

  Future<void> stopScreen() async {
    screenFrames?.cancel();
    screenFrames = null;
    await screen.invokeMethod('stop').catchError((_) {});
    update(() {});
  }

  Future<void> toggleTorch() async {
    final c = camera;
    if (c == null || !c.value.isInitialized) return;
    final next = !_torchOn;
    try {
      await c.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      update(() => _torchOn = next);
      final msg = next ? 'الكشاف اشتغل' : 'الكشاف اتطفى';
      _announce(msg);
      if (assist == 'walk') reflex?.announce(msg);
    } catch (_) {
      update(() => _torchOn = false);
      if (mounted) toast(context, 'الكشاف مش متاح على الجهاز ده');
    }
  }

  Future<void> toggleCamera() async {
    if (screenFrames != null) await stopScreen();
    if (togglingCamera) return;
    togglingCamera = true;
    try {
      if (camera != null) {
        await stopCamera();
      } else {
        final list = await availableCameras();
        if (list.isEmpty) throw 'مفيش كاميرا';
        final back = list.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => list.first);
        final c = CameraController(back, ResolutionPreset.medium, enableAudio: false, imageFormatGroup: ImageFormatGroup.nv21);
        await c.initialize();
        if (!mounted || closed) {
          await c.dispose();
          return;
        }
        await c.setFlashMode(FlashMode.off).catchError((_) {});
        _torchOn = false;
        camera = c;
        seen = DateTime.now();
        await c.startImageStream((image) {
          if (assist == 'walk') reflex?.check(image, back.sensorOrientation);
          sendFrame(image, back.sensorOrientation);
        });
      }
    } catch (e) {
      if (mounted) toast(context, e);
    } finally {
      togglingCamera = false;
      update(() {});
    }
  }

  Reflex? reflex;
  DateTime sent = DateTime(0), quiet = DateTime(0);

  /// من بث الكاميرا على طول مع تحويل آمن لـ NV21 وتعديل الدوران حسب مسكة الموبايل
  Future<void> sendFrame(CameraImage image, int sensorOrientation) async {
    seen = DateTime.now(); // الكاميرا شغالة، حتى لو مفيش نت
    if (ws == null || shooting || DateTime.now().difference(sent).inMilliseconds < 1000) return;
    shooting = true;
    sent = DateTime.now();
    try {
      final turn = reflex?.turn ?? _turn;
      final rotation = (sensorOrientation - turn + 360) % 360;
      final fb = FrameBuffer.fromCameraImage(image, rotation);
      final jpeg = await screen.invokeMethod<Uint8List>('jpeg',
          {'bytes': fb.bytes, 'w': fb.width, 'h': fb.height, 'rotation': fb.rotation});
      if (jpeg != null && !closed && ws != null) {
        _safeSend({
          'realtimeInput': {
            'video': {'mimeType': 'image/jpeg', 'data': base64Encode(jpeg)}
          }
        });
        seen = DateTime.now();
      }
    } catch (_) {
      // فريم ضاع، اللي بعده جاي
    } finally {
      shooting = false;
    }
  }

  Future<void> stopCamera() async {
    frames?.cancel();
    final c = camera;
    camera = null;
    _torchOn = false;
    update(() {});
    if (c != null) {
      try {
        await c.setFlashMode(FlashMode.off);
      } catch (_) {}
      try {
        if (c.value.isStreamingImages) await c.stopImageStream();
      } catch (_) {}
      await c.dispose();
    }
  }

  void onContent(Map c) {
    heard = DateTime.now();
    if (c['interrupted'] == true) {
      queue.clear();
      skip = false;
      awaitingCheck = false;
      flushTurn();
    }
    you += c['inputTranscription']?['text'] ?? '';
    ai += c['outputTranscription']?['text'] ?? '';
    for (final p in c['modelTurn']?['parts'] ?? []) {
      final b64 = p['inlineData']?['data'];
      if (b64 == null) continue;
      turnOpen = true;
      // تنبيه الموبايل شغال: الرد ده كله يتساب، عشان الصوتين ما يدخلوش في بعض
      if (!skip && (reflex?.speaking ?? false)) {
        skip = true;
        queue.clear();
      }
      if (!skip) play(base64Decode(b64));
    }
    if (c['turnComplete'] == true) {
      turnOpen = false;
      skip = false;
      awaitingCheck = false;
      flushTurn();
    }
    update(() {});
  }

  void flushTurn() {
    if (you.trim().isNotEmpty) log.add(Msg(true, you.trim()));
    if (ai.trim().isNotEmpty) log.add(Msg(false, ai.trim(), by: 'مكالمة صوتية'));
    you = ai = '';
  }

  void play(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final samples = [for (var i = 0; i + 1 < bytes.length; i += 2) data.getInt16(i, Endian.little)];
    for (var i = 0; i < samples.length; i += chunk) {
      queue.add(samples.sublist(i, min(i + chunk, samples.length)));
    }
    if (idle && queue.isNotEmpty) {
      idle = false;
      pump();
    }
  }

  void pump() => FlutterPcmSound.feed(PcmArrayInt16.fromList(queue.removeFirst()));

  void onFeed(int remaining) {
    if (closed) return;
    if (queue.isNotEmpty) {
      pump();
    } else if (remaining == 0 && !idle) {
      update(() => idle = true);
    }
  }

  void tapOrb() {
    if (ws == null) {
      if (!connecting) start();
    } else if (!idle) {
      // مقاطعة
      queue.clear();
      skip = turnOpen;
    }
  }

  Future<void> hangUp() async {
    session++;
    _resume = null; // مكالمة جديدة من الأول
    ready = false;
    awaitingCheck = false;
    await mic?.cancel();
    mic = null;
    await recorder.stop().catchError((_) => null);
    queue.clear();
    idle = true;
    turnOpen = skip = false;
    _level.value = 0;
    final s = ws;
    ws = null;
    await s?.close();
    flushTurn();
  }

  bool ending = false;

  Future<void> end() async {
    if (ending) return;
    ending = true;
    assist = null;
    guard?.cancel();
    await stopScreen();
    await stopCamera();
    await hangUp();
    closed = true;
    if (mounted) Navigator.pop(context, log);
  }

  Future<void> choose(String p) async {
    await hangUp();
    update(() => persona = p);
    start();
  }

  @override
  void dispose() {
    closed = true;
    _assistGen++;
    guard?.cancel();
    _gravity?.cancel();
    reflex?.close();
    WakelockPlus.disable();
    frames?.cancel();
    screenFrames?.cancel();
    screen.invokeMethod('stop').catchError((_) {});
    screen.invokeMethod('lock').catchError((_) {}); // المحادثات ما تفضلش فوق قفل الشاشة
    final c = camera;
    camera = null;
    if (c != null) {
      if (_torchOn) c.setFlashMode(FlashMode.off).catchError((_) {});
      c.dispose();
    }
    mic?.cancel();
    final s = ws;
    ws = null;
    s?.close();
    _level.dispose();
    recorder.dispose();
    FlutterPcmSound.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = status.isNotEmpty
        ? status
        : !idle
            ? 'بيتكلم... دوس عشان تقاطعه'
            : muted
                ? 'المايك مقفول'
                : 'سامعك، اتكلم';
    final orbLabel = ws == null
        ? 'اتصل بالمساعد الصوتي'
        : !idle
            ? 'قاطع المساعد'
            : 'المساعد سامعك';
    final caption = ai.isNotEmpty ? ai : you;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) end();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(children: [
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                for (final p in personas.keys)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(label: Text(p), selected: p == persona, onSelected: (_) => choose(p)),
                  ),
              ]),
            ),
            // الكلام المكتوب فوق، والدايرة في النص
            SizedBox(
              height: 150,
              child: SingleChildScrollView(
                reverse: true,
                padding: const EdgeInsets.all(20),
                child: Text(caption, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18)),
              ),
            ),
            if (camera != null)
              Semantics(
                label: 'معاينة الكاميرا شغالة',
                child: SizedBox(
                  height: 200,
                  child: ClipRRect(borderRadius: BorderRadius.circular(20), child: CameraPreview(camera!)),
                ),
              ),
            Expanded(
              child: Center(
                child: Semantics(
                  button: true,
                  label: orbLabel,
                  child: ValueListenableBuilder<double>(
                    valueListenable: _level,
                    builder: (_, lvl, child) => AnimatedScale(
                      duration: const Duration(milliseconds: 120),
                      scale: !idle ? 1.15 : (ready ? 1 + lvl * .35 : .9),
                      child: child,
                    ),
                    child: Orb(
                      size: camera == null ? 170 : 100,
                      icon: !idle ? Icons.graphic_eq : Icons.mic,
                      glow: true,
                      onTap: tapOrb,
                    ),
                  ),
                ),
              ),
            ),
            Padding(padding: const EdgeInsets.all(16), child: Text(label, textAlign: TextAlign.center)),
            if (assist == 'walk')
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(children: [
                  Expanded(
                      child: _modeButton('في الشارع', Icons.directions_walk, !walkHome, () => setMode(false))),
                  const SizedBox(width: 12),
                  Expanded(child: _modeButton('في البيت', Icons.home_outlined, walkHome, () => setMode(true))),
                ]),
              ),
            Wrap(spacing: 12, runSpacing: 4, alignment: WrapAlignment.center, children: [
              for (final m in const {'walk': 'وضع المشي', 'find': 'فين الحاجة؟'}.entries)
                ChoiceChip(
                    label: Text(m.value, style: const TextStyle(fontSize: 18)),
                    selected: assist == m.key,
                    onSelected: (on) => setAssist(on ? m.key : null)),
              if (assist == 'walk') ...[
                // اللي ماشي مع المجرّب بيدوس عليهم
                ActionChip(
                    label: const Text('إنذار غلط'),
                    onPressed: () => Reflex.note('WRONG,${Reflex.lastLine}')),
                ActionChip(
                    label: const Text('فوّت حاجة'),
                    onPressed: () => Reflex.note('MISSED,${Reflex.lastLine}')),
                ActionChip(label: const Text('سجّل حالة'), onPressed: captureCase),
                ActionChip(
                    label: Text(reflex?.tutoring ?? false ? 'وقّف التدريب' : 'أعد التدريب'),
                    onPressed: () async {
                      final r = reflex;
                      if (r == null) return;
                      if (r.tutoring) {
                        await r.stopTutorial();
                        update(() {});
                      } else {
                        await firstRun(r, again: true);
                      }
                    }),
              ],
              if (Reflex.log.isNotEmpty)
                ActionChip(
                    label: const Text('شارك السجل'),
                    onPressed: () => SharePlus.instance.share(ShareParams(text: Reflex.log.join('\n')))),
            ]),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 8,
              children: [
                IconButton.filledTonal(
                    iconSize: 28,
                    tooltip: muted ? 'افتح المايك' : 'كتم المايك',
                    isSelected: muted,
                    onPressed: () => update(() => muted = !muted),
                    icon: Icon(muted ? Icons.mic_off : Icons.mic)),
                IconButton.filledTonal(
                    iconSize: 28,
                    tooltip: camera == null ? 'شغّل الكاميرا' : 'اقفل الكاميرا',
                    isSelected: camera != null,
                    onPressed: toggleCamera,
                    icon: Icon(camera == null ? Icons.videocam_off : Icons.videocam)),
                if (camera != null)
                  IconButton.filledTonal(
                      iconSize: 28,
                      tooltip: _torchOn ? 'اطفي الكشاف' : 'شغّل الكشاف',
                      isSelected: _torchOn,
                      onPressed: toggleTorch,
                      icon: Icon(_torchOn ? Icons.flashlight_on : Icons.flashlight_off)),
                IconButton.filledTonal(
                    iconSize: 28,
                    tooltip: screenFrames != null ? 'اقفل مشاركة الشاشة' : 'مشاركة الشاشة',
                    isSelected: screenFrames != null,
                    onPressed: toggleScreen,
                    icon: const Icon(Icons.screen_share)),
                IconButton.filled(
                    iconSize: 36,
                    tooltip: 'اقفل المكالمة',
                    style: IconButton.styleFrom(backgroundColor: Colors.redAccent),
                    onPressed: end,
                    icon: const Icon(Icons.call_end)),
                IconButton.filledTonal(
                    iconSize: 28,
                    tooltip: headphones ? 'إلغاء وضع السماعة' : 'أنا لابس سماعة',
                    isSelected: headphones,
                    onPressed: () => update(() => headphones = !headphones),
                    icon: Icon(headphones ? Icons.headphones : Icons.volume_up)),
              ],
            ),
            const SizedBox(height: 24),
          ]),
        ),
      ),
    );
  }
}
