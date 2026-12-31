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

  static Msg fromJson(Map j) {
    Uint8List? decodedImage;
    if (j['image'] is String && (j['image'] as String).isNotEmpty) {
      try {
        decodedImage = base64Decode(j['image'] as String);
      } catch (_) {}
    }
    return Msg(
      j['user'] == true,
      '${j['text'] ?? ''}',
      image: decodedImage,
      by: j['by'] as String?,
    );
  }
}

/// قائمة الموديلات المتاحة في الشات، مرتبة من الأذكى والأحدث للأدوات الاحتياطية
const List<Map<String, dynamic>> models = [
  {'id': 'auto', 'label': 'تلقائي (الأذكى والأسرع)'},
  {'id': 'gemini-4-hydrogen', 'label': 'Gemini 4 Hydrogen'},
  {'id': 'gemini-helium', 'label': 'Gemini Helium (الأقوى)'},
  {'id': 'gemini-3.8-flash', 'label': 'Gemini 3.8 Flash'},
  if (serverUrl != '') {'id': 'free', 'label': 'Gemma 4 (مجاني)'},
  {'id': 'groq', 'label': 'GPT-OSS (مفتاح Groq)'},
  {'id': 'router', 'label': 'OpenRouter (مفتاحه)'},
];

/// أقصى سكوت من الموديل قبل ما نجرب غيره
const patience = Duration(seconds: 25);

/// الموديلات اللي بتدعم thinkingConfig.thinkingLevel
const _thinkingModels = {'gemini-4-hydrogen', 'gemini-helium', 'gemini-3.8-flash', 'gemini-4-carbon', 'gemini-4-neon'};

/// تحديد نوع الصورة من أول كام بايت بدل افتراض JPEG دايماً
String detectImageMime(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return 'image/png';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  if (bytes.length >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38) {
    return 'image/gif';
  }
  return 'image/jpeg';
}

/// تعليمات شخصية موحدة وعالية الجودة للمساعد (بدون تعارض بين الأدوات والقيود)
String assistantSystemPrompt({bool web = false, bool remind = false, DateTime? now}) {
  final buf = StringBuffer(
    'أنت "مساعدي"، مساعد ذكي عملي وموثوق. '
    'رد بنفس لغة ولهجة المستخدم (لو بيكتب بالمصري رد بالمصري الطبيعي، ولو فصحى رد بالفصحى، ولو إنجليزي رد بالإنجليزي). '
    'ادخل في الإجابة مباشرة بوضوح وتنظيم واستخدم نقط أو عناوين قصيرة لما الموضوع يحتاج، من غير مقدمات طويلة ولا حشو. '
    'لو مش متأكد من معلومة قول بوضوح إنك مش متأكد، وممنوع التأليف أو الاختراع. ',
  );
  if (web) {
    buf.write('معاك بحث جوجل المباشر: اعتمد على نتايج البحث في الأخبار والمعلومات الحديثة واذكر التفاصيل بوضوح ودقة. ');
  } else {
    buf.write('أنت غير متصل بالإنترنت المباشر في الوضع ده، فلو السؤال عن أخبار لحظية أو أسعار اليوم اقترح على المستخدم يفعّل "بحث في الويب". ');
  }
  if (remind) {
    buf.write(
      'معاك أداتين: set_reminder لضبط تذكير أو مكالمة من التطبيق، و open_feature لفتح شاشة من التطبيق '
      '(مونتاج، فيديو، برمجة، مصاريف، فواتير، كاشف النصب، وضع المشي، إيه قدامي، استوديو الصوت...). '
      'لما المستخدم يطلب يعمل حاجة ليها شاشة افتحها فوراً بالأداة، ولما يسأل سؤال عادي جاوب عليه من غير ما تفتح حاجة. '
      'ما توعدش بتذكير أو مكالمة من غير ما تستدعي set_reminder فعلياً. '
      'الوقت دلوقتي: ${now ?? DateTime.now()}',
    );
  } else if (!web) {
    buf.write('ما توعدش بتنفيذ إجراءات خارج المحادثة زي مكالمة أو إرسال رسالة لو الأدوات مش متاحة.');
  }
  return buf.toString();
}

/// تعليمات الشات لما أداة التذكير متاحة (مبقّاة للتوافق مع أي استدعاء سابق)
String chatRules() => assistantSystemPrompt(remind: true);

/// تجهيز رسائل المحادثة لـ Gemini بحيث تبدأ دايماً بـ user وتدمج الأدوار المتكررة وتحفظ نوع الصورة الصح
List<Map<String, dynamic>> normalizeGeminiContents(List<Msg> chat, {int maxTurns = 30}) {
  var recent = chat.length > maxTurns ? chat.sublist(chat.length - maxTurns) : [...chat];
  while (recent.isNotEmpty && !recent.first.user) {
    recent = recent.sublist(1);
  }
  if (recent.isEmpty) return const [];
  final lastImageIdx = recent.lastIndexWhere((m) => m.user && m.image != null);

  final merged = <Map<String, dynamic>>[];
  for (var i = 0; i < recent.length; i++) {
    final m = recent[i];
    if (m.text.isEmpty && m.image == null) continue;
    final role = m.user ? 'user' : 'model';
    final attachImg = (recent.length > 1 && i == lastImageIdx) || (recent.length == 1 && m.image != null);
    final parts = <Map<String, dynamic>>[
      {'text': m.text.isEmpty ? '(صورة)' : m.text},
      if (attachImg && m.image != null)
        {'inlineData': {'mimeType': detectImageMime(m.image!), 'data': base64Encode(m.image!)}},
    ];
    if (merged.isNotEmpty && merged.last['role'] == role) {
      (merged.last['parts'] as List).addAll(parts);
    } else {
      merged.add({'role': role, 'parts': parts});
    }
  }
  return merged;
}

/// تجهيز رسائل المحادثة بصيغة OpenAI/Cloudflare المتوافقة (user/assistant متبادلة)
List<Map<String, String>> normalizeOpenAiMessages(List<Msg> chat, {int maxTurns = 30}) {
  var recent = chat.length > maxTurns ? chat.sublist(chat.length - maxTurns) : [...chat];
  while (recent.isNotEmpty && !recent.first.user) {
    recent = recent.sublist(1);
  }
  final merged = <Map<String, String>>[];
  for (final m in recent) {
    if (m.text.isEmpty && m.image == null) continue;
    final role = m.user ? 'user' : 'assistant';
    final content = m.text.isEmpty ? '(صورة)' : m.text;
    if (merged.isNotEmpty && merged.last['role'] == role) {
      merged.last['content'] = '${merged.last['content']}\n$content';
    } else {
      merged.add({'role': role, 'content': content});
    }
  }
  return merged;
}

/// تخطيط ترتيب محاولات الموديلات بشكل منطقي ومضمون (قابل للاختبار):
/// - لو المستخدم اختار موديل محدد، يبدأ بيه دايماً.
/// - لو اختار auto ومعاه مفتاح Gemini أو اشتراك، يبدأ بموديلات Gemini الأذكى بدل ما يضيع حصته المجانية على Gemma 4.
/// - لو معندوش مفتاح Gemini ولا اشتراك، يبدأ بـ Gemma 4 المجاني، وبعدها Groq/OpenRouter لو مربوطين.
List<String> planModelOrder({
  required String selectedModel,
  required bool hasGeminiKey,
  required bool hasSubscription,
  required bool hasServer,
  required bool hasGroq,
  required bool hasRouter,
  required bool hasImage,
}) {
  final order = <String>[];
  void add(String id) {
    if (!order.contains(id)) order.add(id);
  }

  final hasGeminiAccess = hasGeminiKey || hasSubscription;
  final canDirect = hasGeminiKey || !hasSubscription;

  if (selectedModel == 'free') {
    if (hasServer) add('free');
    return order;
  }

  if (selectedModel != 'auto') {
    add(selectedModel);
  }

  if (hasGeminiAccess) {
    for (final id in const ['gemini-4-hydrogen', 'gemini-3.8-flash', 'gemini-3.5-flash-lite', 'gemini-helium']) {
      if (canDirect || id == 'gemini-4-hydrogen' || id == 'gemini-3.8-flash') {
        add(id);
      }
    }
    if (!hasImage && hasGroq) add('groq');
    if (!hasImage && hasRouter) add('router');
    if (hasServer) add('free');
  } else {
    if (hasServer) add('free');
    if (!hasImage && hasGroq) add('groq');
    if (!hasImage && hasRouter) add('router');
  }

  return order;
}

/// رد Gemini بيظهر حتة حتة، فمفيش تحميل من غير نهاية
Future<String> geminiStream(String model, List contents,
    {bool web = false,
    bool remind = false,
    String? systemPrompt,
    bool lowThinking = true,
    void Function(String)? onText,
    Stopper? stop,
    Duration? firstWait}) async {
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
    final useRemind = remind && !web;
    final tools = web
        ? [
            {'google_search': {}}
          ]
        : useRemind
            ? [
                {
                  'functionDeclarations': [reminderTool, openTool]
                }
              ]
            : null;
    final effectiveSystem = systemPrompt ?? (web || useRemind ? assistantSystemPrompt(web: web, remind: useRemind) : null);
    final req = http.Request('POST', Uri.parse('$geminiBase/models/$model:streamGenerateContent?alt=sse'))
      ..headers.addAll({'Content-Type': 'application/json', 'x-goog-api-key': key})
      ..body = jsonEncode({
        'contents': contents,
        // تفكير قليل في الشات عشان الرد يبدأ أسرع
        if (lowThinking && _thinkingModels.contains(model))
          'generationConfig': {
            'thinkingConfig': {'thinkingLevel': 'low'}
          },
        if (tools != null) 'tools': tools,
        if (effectiveSystem != null && effectiveSystem.isNotEmpty)
          'systemInstruction': {
            'parts': [
              {'text': effectiveSystem}
            ]
          },
      });
    // مهلة اتصال أولية أقصر عشان ما يعلّقش 30 ثانية لو الموديل مزحوم
    final connectWait = firstWait ?? const Duration(seconds: 15);
    final res = await client.send(req).timeout(connectWait);
    if (res.statusCode != 200) {
      deadline?.cancel();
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
      final dynamic decoded;
      try {
        decoded = jsonDecode(payload);
      } on FormatException {
        continue;
      }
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
  if (remind && !web) {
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

Future<({String text, Uint8List? image})> gemini(String model, List contents,
    {bool web = false,
    bool remind = false,
    String? systemPrompt,
    bool lowThinking = true,
    Stopper? stop,
    Duration limit = long}) async {
  // المشترك بيعدي على السيرفر، والباقي بمفتاحه
  final serverModels = const {'gemini-4-hydrogen', 'gemini-3.8-flash'};
  final viaServer = serverUrl.isNotEmpty && purchaseToken != null && serverModels.contains(model);
  final useRemind = remind && !web;
  final client = http.Client();
  stop?.attach(client);
  final http.Response res;
  try {
    if (stop?.stopped ?? false) return (text: '', image: null);
    if (viaServer) {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) throw 'سجل دخول الأول';
      final idToken = await user.getIdToken().timeout(const Duration(seconds: 15));
      res = await client
          .post(Uri.parse(serverUrl),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $idToken',
              },
              body: jsonEncode({
                'purchaseToken': purchaseToken,
                'contents': contents,
                'web': web,
                if (useRemind) 'remind': true,
                if (useRemind) 'now': '${DateTime.now()}',
              }))
          .timeout(limit);
    } else {
      final tools = web
          ? [
              {'google_search': {}}
            ]
          : useRemind
              ? [
                  {
                    'functionDeclarations': [reminderTool, openTool]
                  }
                ]
              : null;
      final effectiveSystem = systemPrompt ?? (web || useRemind ? assistantSystemPrompt(web: web, remind: useRemind) : null);
      res = await client
          .post(Uri.parse('$geminiBase/models/$model:generateContent'),
              headers: {'Content-Type': 'application/json', 'x-goog-api-key': await keyOf('Gemini')},
              body: jsonEncode({
                'contents': contents,
                if (lowThinking && _thinkingModels.contains(model))
                  'generationConfig': {
                    'thinkingConfig': {'thinkingLevel': 'low'}
                  },
                if (tools != null) 'tools': tools,
                if (effectiveSystem != null && effectiveSystem.isNotEmpty)
                  'systemInstruction': {
                    'parts': [
                      {'text': effectiveSystem}
                    ]
                  },
              }))
          .timeout(limit);
    }
  } catch (_) {
    if (stop?.stopped ?? false) return (text: '', image: null);
    rethrow;
  } finally {
    client.close();
  }
  if (stop?.stopped ?? false) return (text: '', image: null);
  // الاشتراك مش بتاع الحساب ده: نكمّل بمفتاحه
  if (viaServer && res.statusCode == 402) {
    purchaseToken = null;
    return gemini(model, contents,
        web: web, remind: remind, systemPrompt: systemPrompt, lowThinking: lowThinking, stop: stop, limit: limit);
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
    if (useRemind && p['functionCall']?['name'] == 'set_reminder') {
      final done = await runReminder(p['functionCall']['args'] as Map? ?? {});
      text = text.isEmpty ? done : '$text\n$done';
    }
    if (useRemind && p['functionCall']?['name'] == 'open_feature') {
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
    {Stopper? stop, Duration timeout = const Duration(seconds: 25)}) async {
  final client = http.Client();
  stop?.attach(client);
  try {
    if (stop?.stopped ?? false) return '';
    final normalized = normalizeOpenAiMessages(chat);
    final res = await client
        .post(Uri.parse(url),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer ${await keyOf(name)}'},
            body: jsonEncode({
              'model': model,
              'messages': [
                {'role': 'system', 'content': assistantSystemPrompt()},
                ...normalized,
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
  } catch (_) {
    if (stop?.stopped ?? false) return '';
    rethrow;
  } finally {
    client.close();
  }
}

/// الموديل اللي فشل بيتأخر لآخر الدور شوية، بدل ما نستناه مع كل رسالة
final _cooling = <String, DateTime>{};

const _modelLabels = {
  'gemini-4-hydrogen': 'Gemini 4 Hydrogen',
  'gemini-helium': 'Gemini Helium',
  'gemini-3.8-flash': 'Gemini 3.8 Flash',
  'gemini-3.5-flash-lite': 'Gemini 3.5 Flash-Lite',
  'free': 'Gemma 4',
  'groq': 'GPT-OSS',
  'router': 'OpenRouter',
};

Future<Msg> ask(List<Msg> chat,
    {String model = 'auto', bool web = false, bool draw = false, bool remind = false, void Function(String)? onText, Stopper? stop}) async {
  if (chat.isEmpty) throw 'اكتب رسالة الأول';
  final recent = chat.length > 30 ? chat.sublist(chat.length - 30) : chat;
  final lastImage = recent.lastIndexWhere((m) => m.user && m.image != null);
  final geminiContents = normalizeGeminiContents(recent);
  if (geminiContents.isEmpty) throw 'اكتب رسالة الأول';

  Future<Msg> free([Duration? firstWait]) async {
    final image = lastImage < 0 ? null : recent[lastImage].image;
    final mime = image == null ? null : detectImageMime(image);
    final imgPayload = image == null ? null : 'data:$mime;base64,${base64Encode(image)}';
    final text = await freeChat(normalizeOpenAiMessages(recent),
        image: imgPayload, onText: onText, stop: stop, remind: remind && !web, firstWait: firstWait);
    return Msg(false, text, by: 'Gemma 4');
  }

  Future<Msg> google(String m, String by, [Duration? firstWait]) async {
    final useServer = serverUrl.isNotEmpty && purchaseToken != null && (m == 'gemini-4-hydrogen' || m == 'gemini-3.8-flash');
    final sys = assistantSystemPrompt(web: web, remind: remind && !web);
    if (useServer) {
      final r = await gemini(m, geminiContents,
          web: web, remind: remind && !web, systemPrompt: sys, stop: stop, limit: firstWait ?? const Duration(seconds: 25));
      return Msg(false, r.text, image: r.image, by: by);
    }
    final text = await geminiStream(m, geminiContents,
        web: web, remind: remind && !web, systemPrompt: sys, onText: onText, stop: stop, firstWait: firstWait);
    return Msg(false, text, by: by);
  }

  if (draw) {
    final drawContents = normalizeGeminiContents([recent.last], maxTurns: 1);
    try {
      final r = await gemini('gemini-nano-banana-2.1', drawContents, lowThinking: false, stop: stop);
      return Msg(false, r.text, image: r.image, by: 'توليد صور');
    } on Blocked {
      rethrow;
    } catch (_) {
      if (stop?.stopped ?? false) return Msg(false, '');
      final r = await gemini('gemini-3.1-flash-lite-image', drawContents, lowThinking: false, stop: stop);
      return Msg(false, r.text, image: r.image, by: 'توليد صور (سريع)');
    }
  }

  if (web) {
    final webChain = const [
      ('gemini-4-hydrogen', 'بحث جوجل', 14),
      ('gemini-3.8-flash', 'بحث جوجل', 14),
      ('gemini-3.5-flash-lite', 'بحث جوجل (سريع)', 18),
    ];
    Object? lastErr;
    for (var i = 0; i < webChain.length; i++) {
      final (id, by, secs) = webChain[i];
      if (i > 0 && !hasKey.value) break;
      try {
        return await google(id, by, Duration(seconds: secs));
      } on Blocked {
        rethrow;
      } catch (e) {
        if (stop?.stopped ?? false) rethrow;
        lastErr = e;
      }
    }
    throw lastErr ?? 'البحث في الويب فشل، جرّب تاني';
  }

  final hasGroq = (await storage.read(key: 'Groq'))?.isNotEmpty ?? false;
  final hasRouter = (await storage.read(key: 'OpenRouter'))?.isNotEmpty ?? false;
  final chosen = model == 'auto' ? null : (_modelLabels[model] ?? model);

  final ids = planModelOrder(
    selectedModel: model,
    hasGeminiKey: hasKey.value,
    hasSubscription: purchaseToken != null,
    hasServer: serverUrl.isNotEmpty,
    hasGroq: hasGroq,
    hasRouter: hasRouter,
    hasImage: lastImage >= 0,
  );

  if (ids.isEmpty) {
    // يفتح شاشة إضافة مفتاح Gemini لو مفيش أي وسيلة متاحة
    await keyOf('Gemini');
    ids.addAll(const ['gemini-4-hydrogen', 'gemini-3.8-flash', 'gemini-3.5-flash-lite']);
  }

  (String, Future<Msg> Function(Duration)) buildAttempt(String id) {
    final label = _modelLabels[id] ?? id;
    return switch (id) {
      'free' => (label, (d) => free(d)),
      'groq' => (
          label,
          (d) async => Msg(
              false,
              await _compatible('Groq', 'https://api.groq.com/openai/v1/chat/completions', 'openai/gpt-oss-120b', recent,
                  stop: stop, timeout: d),
              by: label)
        ),
      'router' => (
          label,
          (d) async => Msg(
              false,
              await _compatible('OpenRouter', 'https://openrouter.ai/api/v1/chat/completions', 'openrouter/free', recent,
                  stop: stop, timeout: d),
              by: label)
        ),
      _ => (label, (d) => google(id, label, d)),
    };
  }

  final attempts = [for (final id in ids) buildAttempt(id)];
  final now = DateTime.now();
  bool cooling((String, Object) a) => _cooling[a.$1]?.isAfter(now) ?? false;
  // الموديل اللي المستخدم اختاره بالاسم يفضل الأول حتى لو كان في فترة تبريد
  final ordered = [
    ...attempts.where((a) => (chosen != null && a.$1 == chosen) || !cooling(a)),
    ...attempts.where((a) => (chosen == null || a.$1 != chosen) && cooling(a)),
  ];

  final failures = <String>[];
  for (var i = 0; i < ordered.length; i++) {
    final (name, attempt) = ordered[i];
    final patient = i == ordered.length - 1;
    try {
      final seconds = patient ? 25 : (lastImage >= 0 ? 18 : (name == chosen ? 12 : 9));
      final reply = await attempt(Duration(seconds: seconds));
      _cooling.remove(name);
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
        {'text': 'اكتب الكلام اللي في التسجيل الصوتي زي ما هو بالظبط، بنفس اللغة واللهجة، من غير أي إضافة أو تعليق.'},
        {'inlineData': {'mimeType': 'audio/wav', 'data': base64Encode(await File(path).readAsBytes())}},
      ]
    }
  ];
  Object? lastErr;
  for (final model in const ['gemini-4-hydrogen', 'gemini-3.8-flash', 'gemini-3.5-flash-lite']) {
    try {
      final r = await gemini(model, contents, limit: const Duration(seconds: 25));
      return r.text.trim();
    } on Blocked {
      rethrow;
    } catch (e) {
      lastErr = e;
    }
  }
  throw lastErr ?? 'مقدرتش أحوّل الصوت لنص';
}
