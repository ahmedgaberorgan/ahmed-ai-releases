import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'ai.dart';
import 'api.dart';
import 'free.dart';
import 'live.dart';
import 'premium.dart';
import 'scam.dart';

/// يحوّل محتوى Gemini لرسايل متوافقة مع الموديل المجاني (مع حفظ السياق والصورة)
({List<Map<String, String>> messages, String? image})? _toFreePayload(List contents) {
  final messages = <Map<String, String>>[];
  String? image;
  for (final rawTurn in contents) {
    if (rawTurn is! Map) continue;
    final parts = rawTurn['parts'] is List ? rawTurn['parts'] as List : const [];
    final textParts = <String>[];
    for (final p in parts) {
      if (p is! Map) continue;
      if (p['text'] is String && (p['text'] as String).trim().isNotEmpty) {
        textParts.add((p['text'] as String).trim());
      }
      final inline = p['inlineData'];
      if (inline is Map) {
        final mime = '${inline['mimeType'] ?? ''}'.toLowerCase();
        if (!mime.startsWith('image/')) return null; // الصوت أو الفيديو محتاج Gemini
        final data = inline['data'];
        if (data is String && data.isNotEmpty) {
          image = 'data:$mime;base64,$data';
        }
      }
    }
    final role = rawTurn['role'] == 'model' ? 'assistant' : 'user';
    final content = textParts.isEmpty ? (image != null ? '(صورة)' : '') : textParts.join('\n');
    if (content.isEmpty) continue;
    if (messages.isEmpty && role != 'user') continue;
    if (messages.isNotEmpty && messages.last['role'] == role) {
      messages.last['content'] = '${messages.last['content']}\n$content';
    } else {
      messages.add({'role': role, 'content': content});
    }
  }
  if (messages.isEmpty || messages.last['role'] != 'user') return null;
  return (messages: messages, image: image);
}

/// المشترك بيعدي على السيرفر، وصاحب المفتاح على Gemini مباشرة، ومن غيرهم النصوص والصور على الموديل المجاني.
/// بيستخدم gemini() عشان يتجاهل أجزاء التفكير (thought) ويعالج الرفض (Blocked) و 402 بأمان.
Future<String> smart(List contents) async {
  // من غير مفتاح ولا اشتراك: النصوص والصور تروح للموديل المجاني، والصوت لسه محتاج Gemini
  if (!hasKey.value && purchaseToken == null && serverUrl.isNotEmpty) {
    final freeReq = _toFreePayload(contents);
    if (freeReq != null) {
      return freeChat(freeReq.messages, image: freeReq.image);
    }
  }
  final chain = purchaseToken != null && !hasKey.value
      ? const ['gemini-4-hydrogen']
      : const ['gemini-4-hydrogen', 'gemini-3.8-flash', 'gemini-3.5-flash-lite'];
  Object? lastErr;
  for (final model in chain) {
    try {
      return (await gemini(model, contents, limit: const Duration(seconds: 30))).text;
    } on Blocked {
      rethrow;
    } catch (e) {
      lastErr = e;
    }
  }
  // لو Gemini عليه ضغط والمستخدم عنده سيرفر مجاني والطلب نص/صورة، نجرب المجاني كاحتياطي
  if (serverUrl.isNotEmpty) {
    final freeReq = _toFreePayload(contents);
    if (freeReq != null) {
      try {
        return await freeChat(freeReq.messages, image: freeReq.image);
      } catch (_) {}
    }
  }
  throw lastErr ?? 'الخدمة مش متاحة دلوقتي، جرّب تاني';
}

class IdeasSection extends StatefulWidget {
  const IdeasSection({super.key});
  @override
  State<IdeasSection> createState() => _IdeasSectionState();
}

class _IdeasSectionState extends State<IdeasSection> {
  String result = '';
  bool busy = false;

  void call(String note) async {
    liveExtra = note;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const LivePage()));
    liveExtra = '';
  }

  Future<void> study() async {
    final file = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1280, imageQuality: 80);
    if (file == null || !mounted) return;
    setState(() => busy = true);
    try {
      final Uint8List bytes = await file.readAsBytes();
      result = await smart([
        {
          'role': 'user',
          'parts': [
            {'text': 'اشرح الدرس ده بالمصري ببساطة وتنظيم، وبعدين اسأل 5 أسئلة متنوعة، وحط الإجابات النموذجية في الآخر.'},
            {'inlineData': {'mimeType': detectImageMime(bytes), 'data': base64Encode(bytes)}}
          ]
        }
      ]);
    } catch (e) {
      result = friendly(e);
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        OutlinedButton.icon(
            icon: const Icon(Icons.smartphone),
            onPressed: () => call('انت مدرب موبايل لشخص كبير في السن. خطوة واحدة في المرة، بكلام بسيط وبصبر. حذره قبل أي دفع أو باسورد.'),
            label: const Text('مدرّب الموبايل')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
            icon: const Icon(Icons.work_outline),
            onPressed: () => call('اعمل مقابلة شغل: اسأل عن الوظيفة، وبعدين سؤال سؤال، وفي الآخر قيّم الإجابات بصراحة ولطف.'),
            label: const Text('تمرين مقابلة شغل')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
            icon: const Icon(Icons.menu_book),
            onPressed: busy ? null : study,
            label: const Text('صوّر الدرس وذاكر')),
        const SizedBox(height: 8),
        FilledButton.icon(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ScamPage())),
            icon: const Icon(Icons.shield),
            label: const Text('كاشف النصب')),
        if (busy) ...[const SizedBox(height: 12), const LinearProgressIndicator()],
        if (result.isNotEmpty) ...[
          const SizedBox(height: 12),
          Card(child: Padding(padding: const EdgeInsets.all(14), child: SelectableText(result))),
        ],
      ]);
}
