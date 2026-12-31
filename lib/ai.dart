import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'api.dart';
import 'free.dart';
import 'reminder.dart';
import 'features.dart';
import 'account.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'premium.dart' show purchaseToken;

class Msg {
  Msg(this.user, this.text, {this.image, this.by});
  final bool user;
  final String text;
  final Uint8List? image;
  final String? by;

  Map<String, dynamic> toJson() => {
        'user': user,
        'text': text,
        if (image != null) 'image': base64Encode(image!),
        if (by != null) 'by': by,
      };

  static Msg fromJson(Map j) => Msg(
        j['user'] == true,
        '${j['text'] ?? ''}',
        image: j['image'] is String ? base64Decode(j['image'] as String) : null,
        by: j['by'] as String?,
      );
}

const List<Map<String, dynamic>> models = [
  {'id': 'auto', 'label': 'تلقائي'},
  if (serverUrl != '') {'id': 'free', 'label': 'Gemma 4 (مجاني)'},
  {'id': 'gemini-3.8-flash', 'label': 'Gemini 3.8 Flash'},
  {'id': 'gemini-4-hydrogen', 'label': 'Gemini 4 Hydrogen'},
  {'id': 'groq', 'label': 'GPT-OSS (مفتاح Groq)'},
  {'id': 'router', 'label': 'OpenRouter (مفتاحه)'},
];

/// أقصى سكوت من الموديل قبل ما نجرب غيره
const patience = Duration(seconds: 25);

/// رد Gemini بيظهر حتة حتة، فمفيش تحميل من غير نهاية
Future<String> geminiStream(String model, List contents,
    {bool web = false, bool remind = false, void Function(String)? onText, Stopper? stop, Duration? firstWait}) async {
  final key = await keyOf('Gemini');
  final client = http.Client();
  stop?.attach(client);
  var text = '';
  final reminders = <Map>[];
  final features = <Map>[];
  var blocked = false;
  // مهلة أول رد: لو الموديل ساكت نقطع ونجرب اللي بعده
  var late = false;
  final deadline = firstWait == null
      ? null
      : Timer(firstWait, () {
          late = true;
          client.close();
        });
  try {
    if (stop?.stopped ?? false) return text;
    final req = http.Request('POST', Uri.parse('$geminiBase/models/$model:streamGenerateContent?alt=sse'))
      ..headers.addAll({'Content-Type': 'application/json', 'x-goog-api-key': key})
      ..body = jsonEncode({
        'contents': contents,
        // تفكير قليل في الشات عشان الرد يبدأ أسرع
        if (model == 'gemini-3.8-flash' || model == 'gemini-4-hydrogen')
          'generationConfig': {'thinkingConfig': {'thinkingLevel': 'low'}},
        if (web) 'tools': [{'google_search': {}}],
        if (remind) 'tools': [{'functionDeclarations': [reminderTool, openTool]}],
        if (remind) 'systemInstruction': {'parts': [{'text': chatRules()}]},
      });
    // مهلة اتصال أولية أقصر عشان ما يعلّقش 30 ثانية لو الموديل مزحوم
    final connectWait = firstWait ?? const Duration(seconds: 15);
    final res = await client.send(req).timeout(connectWait);
    if (res.statusCode != 200) {
      decode(await http.Response.fromStream(res).timeout(const Duration(seconds: 10)));
    }
    await for (final line in res.stream
        .timeout(patience)
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      deadline?.cancel();
      final payload = line.substring(5).trim();
      if (payload.isEmpty || payload == '[DONE]') continue;
      final decoded = jsonDecode(payload);
      if (decoded is! Map<String, dynamic>) continue;
      if (decoded['error'] != null) throw '${decoded['error']['message'] ?? decoded['error']}';
      if (decoded['promptFeedback']?['blockReason'] != null) blocked = true;
      final candidates = decoded['candidates'] as List?;
      if (candidates == null || candidates.isEmpty) continue;
      if (candidates.first['finishReason'] == 'SAFETY') blocked = true;
      for (final p in candidates.first['content']?['parts'] as List? ?? const []) {
        if (p['thought'] == true) continue;
        final fc = p['functionCall'];
        if (fc is Map) {
          final args = fc['args'] is Map ? fc['args'] as Map : const {};
          if (fc['name'] == 'set_reminder') reminders.add(args);
          if (fc['name'] == 'open_feature') features.add(args);
        }
        final piece = p['text'];
        if (piece is String && piece.isNotEmpty) {
          text += piece;
          onText?.call(text);
        }
      }
    }
  } catch (_) {
    if (!(stop?.stopped ?? false)) {
      if (late && text.isEmpty) throw TimeoutException('الموديل اتأخر');
      if (text.isEmpty) rethrow;
      text += '\n\n(الرد اتقطع)';
    }
  } finally {
    deadline?.cancel();
    client.close();
  }
  if (stop?.stopped ?? false) return text;
  if (remind) {
    for (final r in reminders) {
      final done = await runReminder(r);
      text = text.isEmpty ? done : '$text\n$done';
    }
    for (final f in features) {
      final done = openFeature(f);
      text = text.isEmpty ? done : '$text\n$done';
    }
  }
  if (text.isEmpty) {
    if (blocked) {
      flagUser();
      throw const Blocked(); // رفض محتوى: ما نعيدش الطلب على موديلات تانية
    }
    throw 'مفيش رد، جرّب صيغة تانية';
  }
  return text;
}

class Blocked {
  const Blocked();
  @override
  String toString() => 'الطلب ده اترفض، جرّب صيغة تانية';
}

/// تعليمات الشات لما أداة التذكير متاحة
String chatRules() => 'معاك أداتين: set_reminder للتذكير والمكالمة، و open_feature تفتح شاشة من التطبيق. '
    'لما المستخدم يطلب يعمل حاجة ليها شاشة (مونتاج، برمجة، مصاريف...) افتحها على طول، والسؤال العادي جاوب عليه من غير ما تفتح حاجة. '
    'ما توعدش بمكالمة أو تذكير من غير ما تستخدم الأداة. الوقت دلوقتي: ${DateTime.now()}';

Future<({String text, Uint8List? image})> gemini(String model, List contents,
    {bool web = false, bool remind = false, Duration limit = long}) async {
  // المشترك بيعدي على السيرفر، والباقي بمفتاحه
  final viaServer = serverUrl.isNotEmpty && purchaseToken != null && model == 'gemini-3.8-flash';
  final http.Response res;
  if (viaServer) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw 'سجل دخول الأول';
    final idToken = await user.getIdToken().timeout(const Duration(seconds: 15));
    res = await http
        .post(Uri.parse(serverUrl),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $idToken',
            },
            body: jsonEncode({
              'purchaseToken': purchaseToken,
              'contents': contents,
              'web': web,
              if (remind) 'remind': true,
              if (remind) 'now': '${DateTime.now()}',
            }))
        .timeout(limit);
  } else {
    res = await http
        .post(Uri.parse('$geminiBase/models/$model:generateContent'),
            headers: {'Content-Type': 'application/json', 'x-goog-api-key': await keyOf('Gemini')},
            body: jsonEncode({
              'contents': contents,
              if (model == 'gemini-3.8-flash' || model == 'gemini-4-hydrogen')
                'generationConfig': {'thinkingConfig': {'thinkingLevel': 'low'}},
              if (web) 'tools': [{'google_search': {}}],
              if (remind) 'tools': [{'functionDeclarations': [reminderTool, openTool]}],
              if (remind) 'systemInstruction': {'parts': [{'text': chatRules()}]},
            }))
        .timeout(limit);
  }
  // الاشتراك مش بتاع الحساب ده: نكمّل بمفتاحه
  if (viaServer && res.statusCode == 402) {
    purchaseToken = null;
    return gemini(model, contents, web: web, remind: remind, limit: limit);
  }
  final data = decode(res);
  final candidates = data['candidates'] as List?;
  final first = candidates == null || candidates.isEmpty ? null : candidates.first;
  final blocked = data['promptFeedback']?['blockReason'] != null || first?['finishReason'] == 'SAFETY';
  final parts = first?['content']?['parts'] as List?;
  if (parts == null) {
    if (blocked) {
      flagUser();
      throw const Blocked();
    }
    throw 'مفيش رد، جرّب صيغة تانية';
  }
  Uint8List? image;
  var text = '';
  for (final p in parts) {
    if (p['thought'] == true) continue;
    final piece = p['text'];
    if (piece is String && piece.isNotEmpty) text += piece;
    if (remind && p['functionCall']?['name'] == 'set_reminder') {
      final done = await runReminder(p['functionCall']['args'] as Map? ?? {});
      text = text.isEmpty ? done : '$text\n$done';
    }
    if (remind && p['functionCall']?['name'] == 'open_feature') {
      final done = openFeature(p['functionCall']['args'] as Map? ?? {});
      text = text.isEmpty ? done : '$text\n$done';
    }
    if (p['inlineData']?['data'] is String) image = base64Decode(p['inlineData']['data'] as String);
  }
  if (text.isEmpty && image == null) {
    if (blocked) {
      flagUser();
      throw const Blocked();
    }
    throw 'مفيش رد، جرّب صيغة تانية';
  }
  return (text: text, image: image);
}

Future<String> _compatible(String name, String url, String model, List<Msg> chat,
    {Duration timeout = const Duration(seconds: 25)}) async {
  final res = await http
      .post(Uri.parse(url),
          headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${await keyOf(name)}'},
          body: jsonEncode({
            'model': model,
            'messages': [
              for (final m in chat)
                if (m.text.isNotEmpty || m.image != null)
                  {'role': m.user ? 'user' : 'assistant', 'content': m.text.isEmpty ? '(صورة)' : m.text}
            ],
          }))
      .timeout(timeout);
  final data = decode(res);
  final choices = data is Map ? data['choices'] : null;
  if (choices is! List || choices.isEmpty) throw 'مفيش رد، جرّب صيغة تانية';
  final firstChoice = choices.first;
  final message = firstChoice is Map ? firstChoice['message'] : null;
  final content = message is Map ? message['content'] : null;
  if (content is! String || content.trim().isEmpty) throw 'مفيش رد، جرّب صيغة تانية';
  return content;
}

/// الموديل اللي فشل بيتأخر لآخر الدور شوية، بدل ما نستناه مع كل رسالة
final _cooling = <String, DateTime>{};

Future<Msg> ask(List<Msg> chat,
    {String model = 'auto', bool web = false, bool draw = false, bool remind = false, void Function(String)? onText, Stopper? stop}) async {
  if (chat.isEmpty) throw 'اكتب رسالة الأول';
  final recent = chat.length > 30 ? chat.sublist(chat.length - 30) : chat;
  final lastImage = recent.lastIndexWhere((m) => m.user && m.image != null);
  List contents(List<Msg> list) => [
        for (var i = 0; i < list.length; i++)
          {
            'role': list[i].user ? 'user' : 'model',
            'parts': [
              // رسالة صورة بس نصها فاضي، و Gemini ممكن يرفض الجزء الفاضي
              {'text': list[i].text.isEmpty ? '(صورة)' : list[i].text},
              if (list.length > 1 && i == lastImage || list.length == 1 && list[i].image != null)
                {'inlineData': {'mimeType': 'image/jpeg', 'data': base64Encode(list[i].image!)}},
            ]
          }
      ];
  Future<Msg> free([Duration? firstWait]) async {
    final image = lastImage < 0 ? null : recent[lastImage].image;
    final text = await freeChat([
      for (final m in recent)
        if (m.text.isNotEmpty || m.image != null)
          {'role': m.user ? 'user' : 'assistant', 'content': m.text.isEmpty ? '(صورة)' : m.text}
    ], image: image == null ? null : base64Encode(image), onText: onText, stop: stop, remind: remind, firstWait: firstWait);
    return Msg(false, text, by: 'Gemma 4');
  }

  Future<Msg> google(String m, String by, [Duration? firstWait]) async {
    // المشترك على السيرفر الرد بييجي مرة واحدة — بمهلة معقولة بدل 90 ثانية
    if (serverUrl.isNotEmpty && purchaseToken != null && m == 'gemini-3.8-flash') {
      final r = await gemini(m, contents(recent), web: web, remind: remind && !web, limit: firstWait ?? const Duration(seconds: 25));
      return Msg(false, r.text, image: r.image, by: by);
    }
    final text = await geminiStream(m, contents(recent), web: web, remind: remind && !web, onText: onText, stop: stop, firstWait: firstWait);
    return Msg(false, text, by: by);
  }

  if (draw) {
    final r = await gemini('gemini-nano-banana-2.1', contents([recent.last]));
    return Msg(false, r.text, image: r.image, by: 'توليد صور');
  }
  if (web) {
    try {
      return await google('gemini-3.8-flash', 'بحث جوجل', const Duration(seconds: 12));
    } on Blocked {
      rethrow;
    } catch (_) {
      if ((stop?.stopped ?? false) || !hasKey.value) rethrow;
      return google('gemini-3.5-flash-lite', 'بحث جوجل (سريع)', const Duration(seconds: 15));
    }
  }
  final noKey = !hasKey.value && purchaseToken == null && serverUrl.isNotEmpty;
  if (model == 'free' || model == 'auto' && noKey) return free();
  // الترتيب: الأسرع الأول. ولو اختار موديل بعينه نبدأ بيه، ولو مزحوم أو اتأخر نبدّل بسرعة لموديل شغال
  const names = {
    'gemini-3.8-flash': 'Gemini 3.8 Flash',
    'gemini-3.5-flash-lite': 'Gemini 3.5 Flash-Lite',
    'gemini-4-hydrogen': 'Gemini 4 Hydrogen',
    'groq': 'GPT-OSS',
    'router': 'OpenRouter',
  };
  final chosen = model == 'auto' ? null : names[model] ?? model;
  final canDirect = hasKey.value || purchaseToken == null;
  // بنضيف Groq بس لو المستخدم رابط مفتاحه، من غير ما نطلبه منه
  final hasGroq = (await storage.read(key: 'Groq'))?.isNotEmpty ?? false;
  final hasRouter = (await storage.read(key: 'OpenRouter'))?.isNotEmpty ?? false;
  final attempts = <(String, Future<Msg> Function(Duration))>[
    if (model == 'groq')
      ('GPT-OSS', (d) async => Msg(false, await _compatible('Groq', 'https://api.groq.com/openai/v1/chat/completions', 'openai/gpt-oss-120b', recent, timeout: d), by: 'GPT-OSS'))
    else if (model == 'router')
      ('OpenRouter', (d) async => Msg(false, await _compatible('OpenRouter', 'https://openrouter.ai/api/v1/chat/completions', 'openrouter/free', recent, timeout: d), by: 'OpenRouter'))
    else if (chosen != null)
      (chosen, (d) => google(model, chosen, d)),
    if (serverUrl.isNotEmpty) ('Gemma 4', (d) => free(d)),
    // سيرفرات تانية خالص، لما جوجل تبقى مزحومة. من غير صور
    if (model != 'groq' && hasGroq && lastImage < 0)
      ('Groq', (d) async => Msg(false, await _compatible('Groq', 'https://api.groq.com/openai/v1/chat/completions', 'openai/gpt-oss-120b', recent, timeout: d), by: 'Groq')),
    if (model != 'router' && hasRouter && lastImage < 0)
      ('OpenRouter', (d) async => Msg(false, await _compatible('OpenRouter', 'https://openrouter.ai/api/v1/chat/completions', 'openrouter/free', recent, timeout: d), by: 'OpenRouter')),
    for (final e in const {
      'gemini-3.8-flash': 'Gemini 3.8 Flash',
      'gemini-3.5-flash-lite': 'Gemini 3.5 Flash-Lite',
      'gemini-4-hydrogen': 'Gemini 4 Hydrogen',
    }.entries)
      if (e.key != model && (canDirect || e.key == 'gemini-3.8-flash') && (hasKey.value || purchaseToken != null))
        (e.value, (d) => google(e.key, e.value, d)),
  ];
  final now = DateTime.now();
  bool cooling((String, Object) a) => _cooling[a.$1]?.isAfter(now) ?? false;
  final ordered = [...attempts.where((a) => !cooling(a)), ...attempts.where(cooling)];
  final failures = <String>[];
  for (var i = 0; i < ordered.length; i++) {
    final (name, attempt) = ordered[i];
    // آخر محاولة ناخد فيها وقتنا، والباقي يبدّل بسرعة لو الموديل مزحوم أو ساكت
    final patient = i == ordered.length - 1;
    try {
      final seconds = patient ? 25 : (lastImage >= 0 ? 18 : (name == chosen ? 10 : 8));
      final reply = await attempt(Duration(seconds: seconds));
      _cooling.remove(name);
      // نقول للمستخدم مين اللي رد بدل اللي اختاره
      if (chosen != null && name != chosen) {
        return Msg(false, reply.text, image: reply.image, by: '${reply.by} (بدل $chosen)');
      }
      return reply;
    } on Blocked {
      rethrow;
    } catch (e) {
      if (stop?.stopped ?? false) rethrow;
      final quota = RegExp(r'429|quota|RESOURCE_EXHAUSTED|خلصت|حصة', caseSensitive: false).hasMatch('$e');
      final overloaded = RegExp(r'503|high demand|UNAVAILABLE|overloaded|ضغط', caseSensitive: false).hasMatch('$e');
      _cooling[name] = DateTime.now().add(Duration(minutes: quota ? 10 : (overloaded ? 3 : 2)));
      failures.add('$name: ${friendly(e)}');
    }
  }
  throw 'مفيش موديل رد:\n${failures.join('\n')}';
}

Future<String> transcribe(String path) async {
  final contents = [
    {
      'role': 'user',
      'parts': [
        {'text': 'اكتب الكلام اللي في التسجيل زي ما هو، من غير أي إضافة.'},
        {'inlineData': {'mimeType': 'audio/wav', 'data': base64Encode(await File(path).readAsBytes())}},
      ]
    }
  ];
  try {
    final r = await gemini('gemini-3.8-flash', contents, limit: const Duration(seconds: 25));
    return r.text.trim();
  } on Blocked {
    rethrow;
  } catch (_) {
    final r = await gemini('gemini-3.5-flash-lite', contents, limit: const Duration(seconds: 25));
    return r.text.trim();
  }
}
