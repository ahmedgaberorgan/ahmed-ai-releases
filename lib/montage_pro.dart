import 'dart:io';
import 'package:http/http.dart' as http;
import 'api.dart';
import 'dart:ui' as ui;
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'premium.dart';

Future<String> _temp(String ext) async =>
    '${(await getTemporaryDirectory()).path}/pro_${DateTime.now().microsecondsSinceEpoch}.$ext';

Future<void> _deleteQuiet(String path) async {
  try {
    final f = File(path);
    if (await f.exists()) await f.delete();
  } catch (_) {}
}

Future<void> _ffmpeg(List<String> args) async {
  final s = await FFmpegKit.executeWithArguments(args);
  if (!ReturnCode.isSuccess(await s.getReturnCode())) throw 'المونتاج فشل';
}

Future<bool> _hasAudio(String path) async {
  final info = (await FFprobeKit.getMediaInformation(path)).getMediaInformation();
  return info?.getStreams().any((s) => s.getType() == 'audio') ?? false;
}

/// بنرسم الكلام بـ Flutter عشان العربي يطلع مظبوط
Future<String> _textImage(String text) async {
  final recorder = ui.PictureRecorder();
  final painter = TextPainter(
    text: TextSpan(text: text, style: const TextStyle(fontSize: 44, color: Colors.white, backgroundColor: Colors.black54)),
    textDirection: TextDirection.rtl,
    textAlign: TextAlign.center,
  )..layout(minWidth: 700, maxWidth: 700);
  painter.paint(Canvas(recorder), Offset.zero);
  final image = await recorder.endRecording().toImage(700, painter.height.ceil().clamp(1, 2000));
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final path = await _temp('png');
  await File(path).writeAsBytes(png!.buffer.asUint8List());
  return path;
}

const _fit = 'scale=720:1280:force_original_aspect_ratio=decrease,pad=720:1280:(ow-iw)/2:(oh-ih)/2,setsar=1';

Future<String> addText(String video, String text) async {
  final out = await _temp('mp4');
  final img = await _textImage(text);
  try {
    await _ffmpeg(['-i', video, '-i', img, '-filter_complex',
        '[0:v]$_fit[v];[v][1:v]overlay=(W-w)/2:H-h-120[o]',
        '-map', '[o]', '-map', '0:a?', '-c:v', 'mpeg4', '-q:v', '3', '-c:a', 'aac', out]);
    return out;
  } finally {
    await _deleteQuiet(img);
  }
}

/// يدمج فيديوهين بانتقال ناعم ثانية واحدة (بيدعم فيديوهات بصوت أو من غير صوت)
Future<String> merge(String first, String second) async {
  final info = (await FFprobeKit.getMediaInformation(first)).getMediaInformation();
  final length = double.tryParse(info?.getDuration() ?? '') ?? 0;
  if (length < 2) throw 'أول فيديو قصير جداً';
  final bothAudio = await _hasAudio(first) && await _hasAudio(second);
  final out = await _temp('mp4');
  const v = '$_fit,fps=30,format=yuv420p,settb=AVTB';
  if (bothAudio) {
    await _ffmpeg(['-i', first, '-i', second, '-filter_complex',
        '[0:v]$v[a];[1:v]$v[b];[a][b]xfade=transition=fade:duration=1:offset=${length - 1}[o];[0:a][1:a]acrossfade=d=1[s]',
        '-map', '[o]', '-map', '[s]', '-c:v', 'mpeg4', '-q:v', '3', '-c:a', 'aac', out]);
  } else {
    await _ffmpeg(['-i', first, '-i', second, '-filter_complex',
        '[0:v]$v[a];[1:v]$v[b];[a][b]xfade=transition=fade:duration=1:offset=${length - 1}[o]',
        '-map', '[o]', '-c:v', 'mpeg4', '-q:v', '3', out]);
  }
  return out;
}

/// يسمع الفيديو بـ Whisper ويكتب الكلام عليه بتوقيته
Future<String> captions(String video) async {
  final audio = await _temp('m4a');
  final temps = <String>[audio];
  try {
    await _ffmpeg(['-i', video, '-vn', '-ac', '1', '-ar', '16000', '-c:a', 'aac', audio]);
    final req = http.MultipartRequest('POST', Uri.parse('https://api.groq.com/openai/v1/audio/transcriptions'))
      ..headers['Authorization'] = 'Bearer ${await keyOf('Groq')}'
      ..fields['model'] = 'whisper-large-v3-turbo'
      ..fields['response_format'] = 'verbose_json'
      ..files.add(await http.MultipartFile.fromPath('file', audio));
    final res = await http.Response.fromStream(await req.send().timeout(long)).timeout(long);
    final parts = (decode(res)['segments'] as List? ?? []);
    if (parts.isEmpty) throw 'مفيش كلام في الفيديو';
    if (parts.length > 60) throw 'الفيديو طويل، جرّب مقطع أقصر';
    final inputs = <String>['-i', video];
    var chain = '[0:v]$_fit[v0]';
    var idx = 0;
    for (final part in parts) {
      final start = num.tryParse('${part['start']}')?.toDouble();
      final end = num.tryParse('${part['end']}')?.toDouble();
      final label = '${part['text'] ?? ''}'.trim();
      if (start == null || end == null || !start.isFinite || !end.isFinite || end <= start || label.isEmpty) continue;
      final png = await _textImage(label);
      temps.add(png);
      inputs.addAll(['-i', png]);
      chain += ";[v$idx][${idx + 1}:v]overlay=(W-w)/2:H-h-120:enable='between(t,${start.clamp(0, 86400)},${end.clamp(0, 86400)})'[v${idx + 1}]";
      idx++;
    }
    if (idx == 0) throw 'مفيش كلام واضح في الفيديو';
    final out = await _temp('mp4');
    await _ffmpeg([...inputs, '-filter_complex', chain, '-map', '[v$idx]', '-map', '0:a',
        '-c:v', 'mpeg4', '-q:v', '3', '-c:a', 'aac', out]);
    return out;
  } finally {
    for (final p in temps) {
      await _deleteQuiet(p);
    }
  }
}

Future<String> speed(String video, double x) async {
  final out = await _temp('mp4');
  final audio = await _hasAudio(video);
  await _ffmpeg([
    '-i', video,
    '-vf', 'setpts=PTS/$x',
    if (audio) ...['-af', 'atempo=$x'],
    '-c:v', 'mpeg4', '-q:v', '3',
    if (audio) ...['-c:a', 'aac'],
    out
  ]);
  return out;
}

class ProSection extends StatefulWidget {
  const ProSection({super.key});
  @override
  State<ProSection> createState() => _ProSectionState();
}

class _ProSectionState extends State<ProSection> {
  final text = TextEditingController();
  bool busy = false;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<XFile?> pick() => ImagePicker().pickVideo(source: ImageSource.gallery);

  Future<void> run(Future<String?> Function() job) async {
    if (!premium.value) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('للمشتركين')));
      return;
    }
    setState(() => busy = true);
    try {
      final out = await job();
      if (out != null) await SharePlus.instance.share(ShareParams(files: [XFile(out)]));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(controller: text, decoration: const InputDecoration(labelText: 'كلام على الفيديو')),
        const SizedBox(height: 8),
        OutlinedButton(
            onPressed: busy ? null : () => run(() async {
                  final v = await pick();
                  return v == null || text.text.trim().isEmpty ? null : addText(v.path, text.text.trim());
                }),
            child: const Text('اكتب على فيديو')),
        const SizedBox(height: 8),
        OutlinedButton(
            onPressed: busy ? null : () => run(() async {
                  final a = await pick();
                  final b = a == null ? null : await pick();
                  return b == null ? null : merge(a!.path, b.path);
                }),
            child: const Text('ادمج فيديوهين بانتقال')),
        const SizedBox(height: 8),
        OutlinedButton(
            onPressed: busy ? null : () => run(() async {
                  final v = await pick();
                  return v == null ? null : captions(v.path);
                }),
            child: const Text('ترجمة تلقائية على الفيديو')),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          for (final x in [0.5, 1.5, 2.0])
            ActionChip(
                label: Text('سرعة ${x}x'),
                onPressed: busy ? null : () => run(() async {
                      final v = await pick();
                      return v == null ? null : speed(v.path, x);
                    })),
        ]),
        if (busy) const LinearProgressIndicator(),
      ]);
}
