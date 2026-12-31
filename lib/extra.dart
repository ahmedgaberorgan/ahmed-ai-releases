import 'dart:typed_data';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:timezone/timezone.dart' as tz;
import 'dart:math';
import 'api.dart';
import 'brief.dart';
import 'store.dart';
import 'ideas.dart';
import 'montage_pro.dart';
import 'live.dart';
import 'main.dart';
import 'premium.dart';

final _notes = FlutterLocalNotificationsPlugin();

// ---------- التذكير والاتصال ----------
Future<void> initReminders() => _notes.initialize(
      const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      onDidReceiveNotificationResponse: (r) => openCall(r.id, r.payload),
    );

/// عند الخروج: تذكيرات الحساب ده ما تظهرش لغيره
Future<void> cancelAllNotes() => _notes.cancelAll();

Future<void> openFromLaunch() async {
  final d = await _notes.getNotificationAppLaunchDetails();
  final r = d?.notificationResponse;
  if (d?.didNotificationLaunchApp == true) openCall(r?.id, r?.payload);
}

void openCall(int? id, String? payload) {
  if (FirebaseAuth.instance.currentUser == null || !hasKey.value && serverUrl.isEmpty) return;
  // التذكير العادي يفتح التطبيق بس، من غير شاشة مكالمة
  final String text;
  if (payload == briefPayload) {
    text = briefPayload;
  } else if (payload != null && payload.startsWith(wakePrefix)) {
    text = payload.substring(wakePrefix.length);
  } else if (payload != null && payload.startsWith(callPrefix)) {
    text = payload.substring(callPrefix.length);
  } else {
    return;
  }
  navigator.currentState?.push(MaterialPageRoute(builder: (_) => IncomingCall(id ?? 0, text, puzzle: payload!.startsWith(wakePrefix))));
}

Future<void> schedule(DateTime at, String text, bool call, {bool puzzle = false}) async {
  final android = _notes.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  if (android != null) {
    await android.requestNotificationsPermission();
    await android.requestExactAlarmsPermission();
    if (call) await android.requestFullScreenIntentPermission();
  }
  var notifId = (at.millisecondsSinceEpoch ~/ 1000) & 0x7fffffff;
  if (notifId <= briefId) notifId = briefId + 1;
  await _notes.zonedSchedule(
    notifId,
    call ? 'مساعدك بيتصل بيك' : 'تذكير',
    text,
    tz.TZDateTime.from(at, tz.UTC),
    NotificationDetails(
      android: call
          ? AndroidNotificationDetails('calls', 'المكالمات',
              importance: Importance.max,
              priority: Priority.max,
              category: AndroidNotificationCategory.call,
              fullScreenIntent: true,
              autoCancel: false,
              ongoing: true,
              sound: const UriAndroidNotificationSound('content://settings/system/ringtone'),
              audioAttributesUsage: AudioAttributesUsage.alarm,
              additionalFlags: Int32List.fromList([4])) // يفضل يرن لحد ما ترد
          : const AndroidNotificationDetails('reminders', 'التذكيرات', importance: Importance.high),
    ),
    androidScheduleMode: AndroidScheduleMode.alarmClock,
    payload: '${!call ? notePrefix : puzzle ? wakePrefix : callPrefix}$text',
  );
  // بنحتفظ بالتذكير عشان ملخص الصبح يقوله
  await updateList('reminders', (list) {
    final old = DateTime.now().subtract(const Duration(days: 1));
    list.removeWhere((r) {
      final parsed = DateTime.tryParse('${r['at'] ?? ''}');
      return parsed == null || parsed.isBefore(old);
    });
    list.add({'at': at.toIso8601String(), 'text': text});
  });
}

// ---------- ملخص الصبح ----------
const briefId = 1, briefPayload = 'BRIEF';
const callPrefix = 'CALL:', wakePrefix = 'WAKE:', notePrefix = 'NOTE:';

/// بنحسب الميعاد الجاي كل مرة، فالتوقيت الصيفي بيتظبط لما التطبيق يفتح
Future<void> armBrief() async {
  final saved = await readList('brief');
  if (saved.isEmpty) return;
  final hour = (saved.first['hour'] as num?)?.toInt();
  final minute = (saved.first['minute'] as num?)?.toInt();
  if (hour == null || minute == null || hour < 0 || hour > 23 || minute < 0 || minute > 59) return;
  final now = DateTime.now();
  var at = DateTime(now.year, now.month, now.day, hour, minute);
  if (!at.isAfter(now)) at = DateTime(now.year, now.month, now.day + 1, at.hour, at.minute);
  await _notes.zonedSchedule(
    briefId,
    'صباح الخير',
    'مساعدك بيتصل بملخص يومك',
    tz.TZDateTime.from(at, tz.UTC),
    NotificationDetails(
      android: AndroidNotificationDetails('calls', 'المكالمات',
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.call,
          fullScreenIntent: true,
          sound: const UriAndroidNotificationSound('content://settings/system/ringtone'),
          audioAttributesUsage: AudioAttributesUsage.alarm),
    ),
    androidScheduleMode: AndroidScheduleMode.alarmClock,
    matchDateTimeComponents: DateTimeComponents.time,
    payload: briefPayload,
  );
}

Future<void> enableBrief(TimeOfDay t) async {
  final android = _notes.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  if (android != null) {
    await android.requestNotificationsPermission();
    await android.requestExactAlarmsPermission();
    await android.requestFullScreenIntentPermission();
  }
  await updateList('brief', (list) {
    list
      ..clear()
      ..add({'hour': t.hour, 'minute': t.minute});
  });
  await armBrief();
}

Future<void> disableBrief() async {
  await updateList('brief', (list) => list.clear());
  await _notes.cancel(briefId);
}

/// إلغاء الإشعار بيلغي التكرار كمان، فبنرجّع نظبطه
Future<void> _dismiss(int id) async {
  await _notes.cancel(id);
  if (id == briefId) await armBrief();
}

/// مسألة سهلة، بتظهر بس لو المستخدم طلبها وهو بيظبط المكالمة
Future<bool> awake(BuildContext context) async {
  final a = 2 + Random().nextInt(8), b = 2 + Random().nextInt(8);
  final answer = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('صاحي؟ $a + $b = ؟'),
      content: TextField(controller: answer, keyboardType: TextInputType.number),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, int.tryParse(answer.text.trim()) == a + b), child: const Text('تأكيد'))],
    ),
  );
  Future.delayed(const Duration(milliseconds: 500), answer.dispose);
  return ok == true;
}

class IncomingCall extends StatelessWidget {
  const IncomingCall(this.id, this.text, {this.puzzle = false, super.key});
  final bool puzzle;
  final int id;
  final String text;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false, // زرار الرجوع ما يسيبش المكالمة ترن من غير شاشة
        child: Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.ring_volume, size: 80),
            const SizedBox(height: 12),
            Text(text == briefPayload ? 'ملخص يومك' : text, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 40),
            FilledButton.icon(
                icon: const Icon(Icons.call),
                label: const Text('رد'),
                onPressed: () async {
                  if (puzzle && !await awake(context)) return;
                  final opener = text == briefPayload
                      ? await briefOpener()
                      : 'ابدأ المكالمة انت وفكّر المستخدم بلطف وبالمصري بإن ده ميعاد: $text';
                  await _dismiss(id);
                  if (context.mounted) {
                    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => LivePage(opener: opener)));
                  }
                }),
            TextButton(
                child: const Text('رفض'),
                onPressed: () async {
                  if (puzzle && !await awake(context)) return;
                  await _dismiss(id);
                  if (context.mounted) Navigator.pop(context);
                  const MethodChannel('screen').invokeMethod('lock').catchError((_) {});
                }),
          ]),
        ),
      ));
}

// ---------- المونتاج ----------
const effects = {'من غير': '', 'أبيض وأسود': ',hue=s=0', 'ألوان قوية': ',eq=saturation=1.5:contrast=1.1', 'سينمائي': ',vignette'};

Future<String> montage(String input, String effect) async {
  final scan = await FFmpegKit.executeWithArguments(
      ['-i', input, '-af', 'silencedetect=noise=-30dB:d=0.6', '-f', 'null', '-']);
  final log = await scan.getOutput() ?? '';
  final keep = <String>[];
  var from = 0.0;
  var silent = false;
  for (final m in RegExp(r'silence_(start|end): (-?[\d.]+)').allMatches(log)) {
    final t = double.parse(m[2]!);
    silent = m[1] == 'start';
    // بنسيب هامش صغير عشان الكلام ما يتقطعش
    if (silent) {
      if (t + 0.1 > from) keep.add('between(t,$from,${t + 0.1})');
    } else {
      from = max(0.0, t - 0.1);
    }
  }
  if (!silent) keep.add('gte(t,$from)');
  if (keep.isEmpty) throw 'الفيديو كله ساكت';
  final pick = keep.join('+');
  final out = '${(await getTemporaryDirectory()).path}/edit_${DateTime.now().millisecondsSinceEpoch}.mp4';
  final run = await FFmpegKit.executeWithArguments([
    '-i', input,
    '-vf', "select='$pick',setpts=N/FRAME_RATE/TB$effect",
    '-af', "aselect='$pick',asetpts=N/SR/TB",
    '-c:v', 'mpeg4', '-q:v', '3', '-c:a', 'aac', out
  ]);
  if (!ReturnCode.isSuccess(await run.getReturnCode())) throw 'المونتاج فشل، جرّب فيديو تاني فيه صوت';
  return out;
}

/// كل قسم بيتفتح لوحده من زرار + في الشات
enum Part {
  montage('المونتاج'),
  remind('تذكير ومكالمة'),
  video('فيديو من وصف'),
  learn('تدريب ومذاكرة');

  const Part(this.title);
  final String title;
}

class ExtraPage extends StatefulWidget {
  const ExtraPage(this.part, {super.key});
  final Part part;
  @override
  State<ExtraPage> createState() => _ExtraPageState();
}

class _ExtraPageState extends State<ExtraPage> {
  final text = TextEditingController();
  String effect = '';
  bool call = true, puzzle = false, busy = false;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void say(String s) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> remind() async {
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.now());
    if (time == null) return;
    final now = DateTime.now();
    var at = DateTime(now.year, now.month, now.day, time.hour, time.minute);
    if (!at.isAfter(now)) at = DateTime(now.year, now.month, now.day + 1, time.hour, time.minute);
    try {
      await schedule(at, text.text.trim().isEmpty ? 'اصحى!' : text.text.trim(), call, puzzle: puzzle);
      say('اتظبط الساعة ${time.hour}:${time.minute.toString().padLeft(2, '0')}');
    } catch (e) {
      say('$e');
    }
  }

  Future<void> addMusic() async {
    final video = await ImagePicker().pickVideo(source: ImageSource.gallery);
    final music = await FilePicker.pickFiles(type: FileType.audio);
    if (video == null || music.isEmpty || music.single.path == null) return;
    setState(() => busy = true);
    try {
      final out = '${(await getTemporaryDirectory()).path}/music_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final run = await FFmpegKit.executeWithArguments([
        '-i', video.path, '-i', music.single.path!,
        '-filter_complex', '[1:a]volume=0.2[m];[0:a][m]amix=inputs=2:duration=first[a]',
        '-map', '0:v', '-map', '[a]', '-c:v', 'copy', '-c:a', 'aac', out
      ]);
      if (!ReturnCode.isSuccess(await run.getReturnCode())) throw 'إضافة الموسيقى فشلت';
      await SharePlus.instance.share(ShareParams(files: [XFile(out)]));
    } catch (e) {
      say('$e');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> edit() async {
    final video = await ImagePicker().pickVideo(source: ImageSource.gallery);
    if (video == null) return;
    setState(() => busy = true);
    try {
      final out = await montage(video.path, effect);
      await SharePlus.instance.share(ShareParams(files: [XFile(out)]));
    } catch (e) {
      say('$e');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.part.title)),
        body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: switch (widget.part) {
          Part.remind => [
              TextField(controller: text, decoration: const InputDecoration(labelText: 'فكرني بإيه؟')),
              SwitchListTile(title: const Text('اتصل بيا'), value: call, onChanged: (v) => setState(() => call = v)),
              if (call) SwitchListTile(title: const Text('صحّيني بمسألة حساب'), value: puzzle, onChanged: (v) => setState(() => puzzle = v)),
              FilledButton(onPressed: remind, child: const Text('اختار الوقت')),
            ],
          Part.montage => [
              Wrap(spacing: 8, children: [
                for (final e in effects.entries)
                  ChoiceChip(label: Text(e.key), selected: effect == e.value, onSelected: (_) => setState(() => effect = e.value)),
              ]),
              FilledButton(onPressed: busy ? null : () => premium.value ? edit() : say('المونتاج للمشتركين'), child: const Text('اختار فيديو وشيل السكتات')),
              TextButton(onPressed: busy ? null : () => premium.value ? addMusic() : say('للمشتركين'), child: const Text('ضيف موسيقى خلفية')),
              if (busy) const LinearProgressIndicator(),
              const Divider(height: 40),
              const ProSection(),
            ],
          Part.video => const [PremiumSection()],
          Part.learn => const [IdeasSection()],
        })),
      );
}
