import 'dart:io';
import 'package:archive/archive.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'api.dart';

const _eleven = 'https://api.elevenlabs.io/v1';

Future<String> newPath(String name) async {
  final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/studio');
  await dir.create(recursive: true);
  return '${dir.path}/${DateTime.now().millisecondsSinceEpoch}_$name';
}

Future<String> _write(String name, List<int> bytes) async {
  final path = await newPath(name);
  await File(path).writeAsBytes(bytes);
  return path;
}

Future<void> _ffmpeg(List<String> args) async {
  final session = await FFmpegKit.executeWithArguments(args);
  if (!ReturnCode.isSuccess(await session.getReturnCode())) throw 'مقدرتش أعالج ملف الصوت';
}

// ---------- مجاني وعلى الموبايل نفسه ----------
/// بيلغي الصوت اللي في النص (غالباً المطرب) ويحافظ على الباص. محتاج أغنية ستيريو
const karaokeFilter = '[0:a]aformat=channel_layouts=stereo,asplit[a][b];'
    '[a]lowpass=f=150[low];'
    '[b]highpass=f=150,pan=stereo|c0=c0-c1|c1=c0-c1[side];'
    '[low][side]amix=inputs=2:normalize=0,alimiter=limit=0.95';

Future<String> quickKaraoke(String song) async {
  final out = await newPath('karaoke.m4a');
  await _ffmpeg(['-y', '-i', song, '-vn', '-filter_complex', karaokeFilter, '-c:a', 'aac', '-b:a', '192k', out]);
  return out;
}

/// كلمات الأغنية بالتوقيت (Whisper على Groq)
Future<List<({double start, String text})>> lyrics(String song) async {
  final req = http.MultipartRequest('POST', Uri.parse('https://api.groq.com/openai/v1/audio/transcriptions'))
    ..headers['Authorization'] = 'Bearer ${await keyOf('Groq')}'
    ..fields['model'] = 'whisper-large-v3-turbo'
    ..fields['response_format'] = 'verbose_json'
    ..files.add(await http.MultipartFile.fromPath('file', song));
  final d = decode(await http.Response.fromStream(await req.send().timeout(long)).timeout(long));
  final segments = d is Map && d['segments'] is List ? d['segments'] as List : const [];
  final out = <({double start, String text})>[];
  for (final s in segments) {
    if (s is! Map) continue;
    final start = num.tryParse('${s['start']}')?.toDouble();
    final text = '${s['text'] ?? ''}'.trim();
    if (start != null && start.isFinite && text.isNotEmpty) {
      out.add((start: start, text: text));
    }
  }
  return out;
}

// ---------- احترافي (مفتاح ElevenLabs بتاع المستخدم) ----------
Future<http.Response> _upload(String url, Map<String, String> fields, String field, String path) async {
  final req = http.MultipartRequest('POST', Uri.parse(url))
    ..headers['xi-api-key'] = await keyOf('ElevenLabs')
    ..fields.addAll(fields)
    ..files.add(await http.MultipartFile.fromPath(field, path));
  final res = await http.Response.fromStream(await req.send().timeout(long)).timeout(long);
  if (res.statusCode >= 300) decode(res); // بيرمي رسالة الخطأ
  return res;
}

Future<({String vocals, String music})> separate(String song) async {
  final res = await _upload(
      '$_eleven/music/stem-separation?output_format=mp3_44100_128', {'stem_variation_id': 'two_stems_v1'}, 'file', song);
  String? vocals, music;
  const maxEntryBytes = 35 * 1024 * 1024;
  const maxTotalBytes = 60 * 1024 * 1024;
  var total = 0;
  for (final f in ZipDecoder().decodeBytes(res.bodyBytes)) {
    if (!f.isFile) continue;
    final name = f.name.split('/').last.toLowerCase();
    final isMusic = RegExp(r'instrumental|no[_ -]?vocals|accompaniment|other|music|backing').hasMatch(name);
    if (!isMusic && !name.contains('vocal')) continue;
    if (f.size > maxEntryBytes || total + f.size > maxTotalBytes) throw 'حجم الملفات الراجعة كبير أوي';
    final bytes = f.content as List<int>;
    total += bytes.length;
    if (bytes.length > maxEntryBytes || total > maxTotalBytes) throw 'حجم الملفات الراجعة كبير أوي';
    final path = await _write(isMusic ? 'music.mp3' : 'vocals.mp3', bytes);
    if (isMusic) {
      music = path;
    } else {
      vocals = path;
    }
  }
  if (vocals == null || music == null) throw 'شكل الملفات الراجعة غير متوقع';
  return (vocals: vocals, music: music);
}

Future<bool> hasVoice() async => await storage.read(key: 'voiceId') != null;

Future<void> cloneVoice(String sample) async {
  final res = await _upload('$_eleven/voices/add', {'name': 'صوتي', 'remove_background_noise': 'true'}, 'files', sample);
  final id = decode(res)['voice_id'];
  if (id is! String || id.isEmpty) throw 'مقدرتش أحفظ نسخة الصوت';
  await storage.write(key: 'voiceId', value: id);
}

Future<void> deleteVoice() async {
  final id = await storage.read(key: 'voiceId');
  if (id == null || id.isEmpty) return;
  final res = await http.delete(Uri.parse('$_eleven/voices/${Uri.encodeComponent(id)}'),
      headers: {'xi-api-key': await keyOf('ElevenLabs')}).timeout(wait);
  // لو الصوت اتمسح بالفعل من الموقع (404)، نمسح الـ ID المحلي عشان ما يفضلش معلق
  if (res.statusCode >= 300 && res.statusCode != 404) decode(res);
  await storage.delete(key: 'voiceId');
}

Future<String> sing(String vocals) async {
  final id = await storage.read(key: 'voiceId');
  if (id == null || id.isEmpty) throw 'سجّل صوتك الأول';
  final res = await _upload('$_eleven/speech-to-speech/${Uri.encodeComponent(id)}?output_format=mp3_44100_128',
      {'model_id': 'eleven_voice_changer_v2'}, 'audio', vocals);
  return _write('my_vocals.mp3', res.bodyBytes);
}

Future<String> mix(String music, String vocals) async {
  final out = await newPath('cover.m4a');
  await _ffmpeg(['-y', '-i', music, '-i', vocals, '-filter_complex',
      'amix=inputs=2:duration=longest:normalize=0,alimiter=limit=0.95', '-c:a', 'aac', '-b:a', '192k', out]);
  return out;
}
