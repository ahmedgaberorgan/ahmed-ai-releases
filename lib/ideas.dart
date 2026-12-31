import 'dart:convert';
import 'dart:typed_data';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'ai.dart';
import 'api.dart';
import 'free.dart';
import 'live.dart';
import 'premium.dart';
import 'scam.dart';

/// المشترك بيعدي على السيرفر بمفتاحك، وغيره بمفتاحه
Future<String> smart(List contents) async {
  // من غير مفتاح ولا اشتراك: النصوص والصور تروح للموديل المجاني، والصوت لسه محتاج Gemini
  if (!hasKey.value && purchaseToken == null && serverUrl.isNotEmpty) {
    final parts = contents.last['parts'] as List;
    final files = [for (final p in parts) if (p['inlineData'] != null) p['inlineData']];
    if (files.every((f) => '${f['mimeType']}'.startsWith('image/'))) {
      return freeChat([
        {'role': 'user', 'content': parts.map((p) => p['text'] ?? '').join('\n')}
      ], image: files.isEmpty ? null : files.first['data'] as String);
    }
  }
  Future<String> direct() async {
    try {
      return (await gemini('gemini-3.8-flash', contents, limit: const Duration(seconds: 25))).text;
    } on Blocked {
      rethrow;
    } catch (_) {
      return (await gemini('gemini-3.5-flash-lite', contents, limit: const Duration(seconds: 25))).text;
    }
  }
  if (serverUrl.isEmpty || purchaseToken == null) return direct();
  final res = await http
      .post(Uri.parse(serverUrl),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${await FirebaseAuth.instance.currentUser!.getIdToken()}',
          },
          body: jsonEncode({'purchaseToken': purchaseToken, 'contents': contents}))
      .timeout(const Duration(seconds: 25));
  if (res.statusCode == 402) {
    purchaseToken = null;
    return direct();
  }
  return (decode(res)['candidates'][0]['content']['parts'] as List).map((p) => p['text'] ?? '').join();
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
            {'text': 'اشرح الدرس ده بالمصري ببساطة، وبعدين اسأل 5 أسئلة، وحط الإجابات في الآخر.'},
            {'inlineData': {'mimeType': 'image/jpeg', 'data': base64Encode(bytes)}}
          ]
        }
      ]);
    } catch (e) {
      result = friendly(e);
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        OutlinedButton(
            onPressed: () => call('انت مدرب موبايل لشخص كبير في السن. خطوة واحدة في المرة، بكلام بسيط وبصبر. حذره قبل أي دفع أو باسورد.'),
            child: const Text('مدرّب الموبايل')),
        OutlinedButton(
            onPressed: () => call('اعمل مقابلة شغل: اسأل عن الوظيفة، وبعدين سؤال سؤال، وفي الآخر قيّم الإجابات بصراحة ولطف.'),
            child: const Text('تمرين مقابلة شغل')),
        OutlinedButton(onPressed: busy ? null : study, child: const Text('صوّر الدرس وذاكر')),
        FilledButton.icon(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ScamPage())),
            icon: const Icon(Icons.shield),
            label: const Text('كاشف النصب')),
        if (busy) const LinearProgressIndicator(),
        SelectableText(result),
      ]);
}
