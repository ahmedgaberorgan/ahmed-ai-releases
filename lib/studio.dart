import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams;
import 'audio_api.dart';
import 'karaoke.dart';
import 'theme.dart';

const script = 'أنا بسجّل صوتي بنفسي، وموافق إن التطبيق يعمل منه نسخة. '
    'النهارده الجو حلو، والشمس طالعة من بدري. بحب أسمع المزيكا وأنا ماشي في الشارع، '
    'وساعات بدندن مع الأغنية من غير ما آخد بالي.\n\nكمّل اتكلم أو غني بصوتك الطبيعي لحد دقيقة على الأقل، في مكان هادي.';

class StudioPage extends StatefulWidget {
  const StudioPage({super.key});
  @override
  State<StudioPage> createState() => _StudioPageState();
}

class _StudioPageState extends State<StudioPage> {
  final recorder = AudioRecorder();
  final player = AudioPlayer();
  final results = <(String, String)>[];
  XFile? song;
  ({String vocals, String music})? stems;
  String? playing, stage;
  bool voiceReady = false;
  Timer? timer;
  int seconds = 0;
  bool agreed = false, recording = false;

  @override
  void initState() {
    super.initState();
    hasVoice().then((v) {
      if (mounted) setState(() => voiceReady = v);
    }).catchError((_) {});
    player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => playing = null);
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    recorder.dispose();
    player.dispose();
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

  Future<void> pickSong() async {
    final f = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'audio', mimeTypes: ['audio/*'])
    ]);
    if (f != null && mounted) {
      setState(() {
        song = f;
        stems = null;
        results.clear();
      });
    }
  }

  Future<({String vocals, String music})> split() async => stems ??= await separate(song!.path);

  void add(String title, String path) {
    results.removeWhere((r) => r.$1 == title);
    results.add((title, path));
  }

  void extract(bool vocals) => run('بفصل الصوت عن الموسيقى...', () async {
        final s = await split();
        vocals ? add('صوت المطرب بس', s.vocals) : add('الموسيقى بس', s.music);
      });

  void cover() => run('بغني بصوتك... ممكن ياخد كام دقيقة', () async {
        final s = await split();
        final mine = await sing(s.vocals);
        add('الأغنية بصوتك', await mix(s.music, mine));
      });

  void quick() => run('بشيل المطرب على الموبايل...', () async {
        add('كاريوكي سريع', await quickKaraoke(song!.path));
      });

  void karaoke() => run('بطلّع كلمات الأغنية...', () async {
        final lines = await lyrics(song!.path);
        final music = stems?.music ?? await quickKaraoke(song!.path);
        if (lines.isEmpty) throw 'ما لقيتش كلام في الأغنية';
        await player.stop();
        playing = null;
        if (mounted) {
          Navigator.push(context, MaterialPageRoute(builder: (_) => KaraokePage(music: music, lines: lines)));
        }
      });

  Future<void> recordVoice() async {
    if (!recording) {
      if (!await recorder.hasPermission()) {
        if (mounted) toast(context, 'اسمح باستخدام الميكروفون');
        return;
      }
      await recorder.start(const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 44100, numChannels: 1),
          path: await newPath('sample.wav'));
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          timer?.cancel();
          return;
        }
        setState(() => seconds++);
      });
      setState(() {
        recording = true;
        seconds = 0;
      });
    } else {
      timer?.cancel();
      final path = await recorder.stop();
      setState(() => recording = false);
      if (path == null) return;
      if (seconds < 45) {
        if (mounted) toast(context, 'التسجيل قصير، محتاج دقيقة تقريباً');
        return;
      }
      await run('بعمل نسخة من صوتك...', () async {
        await cloneVoice(path);
        voiceReady = true;
      });
    }
  }

  void removeVoice() => run('بمسح صوتك...', () async {
        await deleteVoice();
        voiceReady = false;
      });

  Future<void> toggle(String path) async {
    if (playing == path) {
      await player.stop();
      setState(() => playing = null);
    } else {
      await player.play(DeviceFileSource(path));
      setState(() => playing = path);
    }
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
    final can = song != null && stage == null && !recording;
    return Scaffold(
      appBar: AppBar(title: const Text('استوديو الصوت')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        if (stage != null) section(stage!, const [LinearProgressIndicator()]),
        section('1. اختار الأغنية', [
          OutlinedButton.icon(
              onPressed: stage == null ? pickSong : null,
              icon: const Icon(Icons.library_music),
              label: Text(song?.name ?? 'اختار ملف من الموبايل', overflow: TextOverflow.ellipsis)),
        ]),
        section('2. افصل', [
          FilledButton.icon(onPressed: can ? quick : null, icon: const Icon(Icons.bolt), label: const Text('كاريوكي سريع (مجاني)')),
          const Text('الجودة متوسطة، وبيشتغل على أغاني ستيريو. الأزرار الاحترافية محتاجة مفتاح ElevenLabs.',
              style: TextStyle(fontSize: 12, color: Colors.white54)),
          const SizedBox(height: 8),
          FilledButton.icon(onPressed: can ? () => extract(false) : null, icon: const Icon(Icons.piano), label: const Text('شيل المطرب (احترافي)')),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(onPressed: can ? () => extract(true) : null, icon: const Icon(Icons.record_voice_over), label: const Text('شيل الموسيقى (احترافي)')),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: can ? karaoke : null, icon: const Icon(Icons.lyrics), label: const Text('كاريوكي بالكلمات')),
        ]),
        section('3. غنّيها بصوتك', [
          if (!voiceReady) ...[
            const Text(script, style: TextStyle(height: 1.7, color: Colors.white70)),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: agreed,
              onChanged: recording ? null : (v) => setState(() => agreed = v!),
              title: const Text('ده صوتي أنا'),
            ),
            FilledButton.icon(
                onPressed: (agreed && stage == null) ? recordVoice : null,
                icon: Icon(recording ? Icons.stop : Icons.mic),
                label: Text(recording ? 'وقّف ($seconds ث)' : 'سجّل صوتك')),
          ] else ...[
            FilledButton.icon(onPressed: can ? cover : null, icon: const Icon(Icons.auto_awesome), label: const Text('اعمل الأغنية بصوتي')),
            const Text('الأغنية لازم تكون أقل من 5 دقايق', style: TextStyle(fontSize: 12, color: Colors.white54)),
            TextButton(onPressed: stage == null ? removeVoice : null, child: const Text('امسح نسخة صوتي')),
          ],
        ]),
        if (results.isNotEmpty)
          section('النتايج', [
            for (final (title, path) in results)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Orb(size: 42, icon: playing == path ? Icons.stop : Icons.play_arrow, onTap: () => toggle(path)),
                title: Text(title),
                trailing: IconButton(
                    icon: const Icon(Icons.share),
                    onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(path)]))),
              ),
          ]),
      ]),
    );
  }
}
