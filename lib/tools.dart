import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams;
import 'ai.dart';
import 'audio_api.dart';
import 'dub.dart';
import 'theme.dart';

class ToolsPage extends StatefulWidget {
  const ToolsPage({super.key});
  @override
  State<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<ToolsPage> {
  final recorder = AudioRecorder();
  Timer? timer;
  int seconds = 0;
  bool recording = false;
  String? stage, summary, dubbed;

  @override
  void dispose() {
    timer?.cancel();
    recorder.dispose();
    super.dispose();
  }

  Future<void> run(String label, Future<void> Function() job) async {
    if (stage != null) return;
    setState(() => stage = label);
    try {
      await job();
    } catch (e) {
      if (mounted) toast(context, e);
    }
    if (mounted) setState(() => stage = null);
  }

  // ---------- ملخص الاجتماعات ----------
  Future<void> toggleMeeting() async {
    if (!recording) {
      if (!await recorder.hasPermission()) {
        if (mounted) toast(context, 'اسمح باستخدام الميكروفون');
        return;
      }
      await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 32000, sampleRate: 16000, numChannels: 1),
          path: await newPath('meeting.m4a'));
      setState(() {
        recording = true;
        seconds = 0;
        summary = null;
      });
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          timer?.cancel();
          return;
        }
        setState(() => seconds++);
        if (seconds >= 45 * 60) stopMeeting(); // حد الحجم
      });
    } else {
      await stopMeeting();
    }
  }

  Future<void> stopMeeting() async {
    if (!recording) return;
    recording = false;
    timer?.cancel();
    final path = await recorder.stop();
    if (mounted) setState(() {});
    if (path != null) await summarize(path);
  }

  String? unsummarized; // لو التلخيص فشل، التسجيل ما يضيعش

  Future<void> summarize(String path) => run('بلخّص التسجيل...', () async {
        unsummarized = path;
        final audio = base64Encode(await File(path).readAsBytes());
        final contents = [
          {
            'role': 'user',
            'parts': [
              {'text': 'ده تسجيل اجتماع أو محاضرة. اكتب بالعربي: ملخص قصير، أهم النقط، القرارات، والمهام ومين مسؤول عنها. ما تضيفش حاجة ما اتقالتش.'},
              {'inlineData': {'mimeType': 'audio/mp4', 'data': audio}},
            ]
          }
        ];
        Object? lastErr;
        String? out;
        for (final m in const ['gemini-4-hydrogen', 'gemini-3.8-flash', 'gemini-3.5-flash-lite']) {
          try {
            out = (await gemini(m, contents)).text;
            break;
          } on Blocked {
            rethrow;
          } catch (e) {
            lastErr = e;
          }
        }
        if (out == null) throw lastErr ?? 'التلخيص فشل، جرّب تاني';
        summary = out;
        unsummarized = null;
      });

  // ---------- دبلجة الفيديو ----------
  Future<void> dub(String lang) async {
    final video = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'video', mimeTypes: ['video/mp4'])
    ]);
    if (video == null || !mounted) return;
    // تقليد الصوت محتاج إذن صاحبه
    final studio = dubUrl.isNotEmpty &&
        await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('دبلجة بنفس صوت المتكلم؟'),
                content: const Text('اختار "معايا إذن" بس لو الأصوات دي صوتك أو أصحابها موافقين. '
                    'الصوت هيتبعت لسيرفر الاستوديو. ليك دقيقتين كل أسبوع.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لأ، صوت عادي')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('معايا إذن')),
                ],
              ),
            ) ==
            true;
    await run('بدبلج الفيديو... سيب التطبيق مفتوح', () async {
      if (await video.length() > 50 * 1024 * 1024) throw 'الفيديو لازم يكون أقل من 50 ميجا';
      void step(String s) {
        if (mounted) setState(() => stage = s);
      }

      if (studio) {
        try {
          dubbed = await studioDub(video.path, lang, step);
          return;
        } on StudioPaused {
          if (!mounted) return;
          final normal = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('الميزة واقفة مؤقتاً'),
              content: const Text('الدبلجة بنفس صوت المتكلم متوقفة دلوقتي وجاري العمل على رجوعها. '
                  'تحب ندبلج الفيديو بصوت عادي؟'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لأ، بعدين')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('دبلج بصوت عادي')),
              ],
            ),
          );
          if (normal != true) return;
        } catch (e) {
          if (mounted) toast(context, 'هعملها بالصوت العادي: $e');
        }
      }
      final r = await dubVideo(video.path, lang, step);
      dubbed = r.path;
      if (r.device && mounted) toast(context, 'اتعملت بصوت الموبايل لأن حصة Gemini خلصت');
    });
  }

  Widget section(String title, List<Widget> children) => Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(22), border: Border.all(color: Colors.white10)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          ...children,
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final free = stage == null && !recording;
    final clock = '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    return Scaffold(
      appBar: AppBar(title: const Text('أدوات')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        if (stage != null) section(stage!, const [LinearProgressIndicator()]),
        section('ملخّص الاجتماعات والمحاضرات', [
          const Text('بلّغ الموجودين إنك بتسجل. سيب التطبيق مفتوح.', style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 8),
          FilledButton.icon(
              onPressed: stage == null ? toggleMeeting : null,
              icon: Icon(recording ? Icons.stop : Icons.mic),
              label: Text(recording ? 'وقّف ولخّص ($clock)' : 'ابدأ التسجيل')),
          if (unsummarized != null && stage == null)
            TextButton(onPressed: () => summarize(unsummarized!), child: const Text('جرّب التلخيص تاني')),
          if (summary != null) ...[
            const SizedBox(height: 12),
            SelectionArea(child: GptMarkdown(summary!, textDirection: TextDirection.rtl)),
            TextButton.icon(
                onPressed: () => SharePlus.instance.share(ShareParams(text: summary)),
                icon: const Icon(Icons.share),
                label: const Text('شارك الملخص')),
          ],
        ]),
        section('دبلجة الفيديو (مجاني، من غير علامة مائية)', [
          const Text('صوت الفيديو بيتبعت لجوجل بمفتاحك عشان يترجمه.', style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: free ? () => dub('ar') : null, icon: const Icon(Icons.translate), label: const Text('دبلج فيديو للعربي')),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(onPressed: free ? () => dub('en') : null, icon: const Icon(Icons.translate), label: const Text('دبلج فيديو للإنجليزي')),
          if (dubbed != null)
            TextButton.icon(
                onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(dubbed!)])),
                icon: const Icon(Icons.ios_share),
                label: const Text('افتح أو شارك الفيديو المدبلج')),
        ]),
      ]),
    );
  }
}
