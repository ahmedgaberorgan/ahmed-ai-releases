import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'theme.dart';

class KaraokePage extends StatefulWidget {
  const KaraokePage({super.key, required this.music, required this.lines});
  final String music;
  final List<({double start, String text})> lines;
  @override
  State<KaraokePage> createState() => _KaraokePageState();
}

class _KaraokePageState extends State<KaraokePage> {
  final player = AudioPlayer();
  int now = -1;
  bool playing = true;

  @override
  void initState() {
    super.initState();
    player.onPositionChanged.listen((p) {
      final i = widget.lines.lastIndexWhere((l) => l.start * 1000 <= p.inMilliseconds + 200);
      if (mounted && i != now) setState(() => now = i);
    });
    player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => playing = false);
    });
    player.play(DeviceFileSource(widget.music));
  }

  @override
  void dispose() {
    player.dispose();
    super.dispose();
  }

  void toggle() {
    if (playing) {
      player.pause();
    } else if (player.state == PlayerState.paused) {
      player.resume();
    } else {
      player.play(DeviceFileSource(widget.music));
    }
    setState(() => playing = !playing);
  }

  @override
  Widget build(BuildContext context) {
    // السطر اللي فات، الحالي، واللي جاي
    Widget line(int i, {bool main = false}) => Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            i >= 0 && i < widget.lines.length ? widget.lines[i].text : '',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: main ? 30 : 18,
                fontWeight: main ? FontWeight.bold : FontWeight.normal,
                color: main ? cyan : Colors.white38),
          ),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('كاريوكي')),
      body: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        line(now - 1),
        line(now, main: true),
        line(now + 1),
        const SizedBox(height: 40),
        Orb(size: 72, icon: playing ? Icons.pause : Icons.play_arrow, glow: true, onTap: toggle),
      ]),
    );
  }
}
