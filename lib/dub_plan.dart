// حسابات الدبلجة من غير أي مكتبات، عشان تتجرب لوحدها

typedef Line = ({double start, double end, bool female, String text});
typedef Clip = ({double at, double speed, double length});

/// بيلم الجمل المتقاربة في مقاطع، لأن الحصة المجانية للنطق قليلة (طلبات قليلة في اليوم)
List<Line> groupLines(List<Line> lines, {int maxBlocks = 8}) {
  final sorted = [...lines]..sort((a, b) => a.start.compareTo(b.start));
  var out = sorted;
  for (final limit in const [10.0, 20.0, 35.0, 60.0]) {
    out = [];
    for (final l in sorted) {
      final p = out.isEmpty ? null : out.last;
      if (p != null && p.female == l.female && l.start - p.end <= 1.5 && l.end - p.start <= limit) {
        out.last = (start: p.start, end: l.end, female: p.female, text: '${p.text} ${l.text}');
      } else {
        out.add(l);
      }
    }
    if (out.length <= maxBlocks) break;
  }
  return out;
}

/// مكان كل مقطع وسرعته: بنسرّع لحد 1.35 بس، ومفيش صوتين فوق بعض
List<Clip> schedule(List<Line> blocks, List<double> durations, double total) {
  final clips = <Clip>[];
  var free = 0.0;
  for (var i = 0; i < blocks.length; i++) {
    final at = blocks[i].start > free ? blocks[i].start : free;
    final until = i + 1 < blocks.length ? blocks[i + 1].start : total;
    final room = until - at;
    final speed = room <= 0 ? 1.35 : (durations[i] / room).clamp(1.0, 1.35).toDouble();
    final length = durations[i] / speed;
    clips.add((at: at, speed: speed, length: length));
    free = at + length;
  }
  return clips;
}

/// الصوت الأصلي بيوطى وقت الكلام المدبلج بس، وبيفضل عادي في الباقي
String dubFilter(List<Clip> clips) {
  String n(double v) => v.toStringAsFixed(3);
  final talking = clips.map((c) => 'between(t,${n(c.at)},${n(c.at + c.length)})').join('+');
  final parts = <String>[
    "[0:a]aresample=48000,aformat=channel_layouts=stereo,volume='if(gt($talking,0),0.12,0.9)':eval=frame[bg]",
    for (var i = 0; i < clips.length; i++)
      '[${i + 1}:a]aresample=48000,aformat=channel_layouts=stereo,atempo=${n(clips[i].speed)},'
          'adelay=${(clips[i].at * 1000).round()}:all=1[c$i]',
  ];
  final labels = [for (var i = 0; i < clips.length; i++) '[c$i]'].join();
  parts.add('[bg]${labels}amix=inputs=${clips.length + 1}:duration=first:normalize=0,alimiter=limit=0.95[a]');
  return parts.join(';');
}
