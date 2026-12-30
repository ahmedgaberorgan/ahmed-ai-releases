import 'package:flutter/material.dart';
import 'expenses.dart';
import 'extra.dart' show enableBrief, disableBrief;
import 'store.dart';
import 'theme.dart';

/// الكلام اللي المساعد بيبدأ بيه مكالمة الصبح
Future<String> briefOpener() async {
  final now = DateTime.now();
  final today = <String>[];
  try {
    for (final r in await readList('reminders')) {
      final at = DateTime.tryParse('${r['at'] ?? ''}');
      final text = '${r['text'] ?? ''}'.trim();
      if (at != null && DateUtils.isSameDay(at, now) && text.isNotEmpty) today.add(text);
    }
  } catch (_) {}
  var spent = 0.0;
  try {
    spent = total(thisMonth(await readList('expenses')));
  } catch (_) {}
  return 'ابدأ المكالمة انت: صبّح عليا وقولي ملخص قصير بالمصري. '
      'تذكيرات النهارده: ${today.isEmpty ? 'مفيش' : today.join('، ')}. '
      'مصاريف الشهر لحد دلوقتي: ${spent.toStringAsFixed(0)} جنيه.';
}

class BriefPage extends StatefulWidget {
  const BriefPage({super.key});
  @override
  State<BriefPage> createState() => _BriefPageState();
}

class _BriefPageState extends State<BriefPage> {
  TimeOfDay? time;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    readList('brief').then((list) {
      if (!mounted || list.isEmpty) return;
      final h = (list.first['hour'] as num?)?.toInt();
      final m = (list.first['minute'] as num?)?.toInt();
      if (h != null && m != null && h >= 0 && h < 24 && m >= 0 && m < 60) {
        setState(() => time = TimeOfDay(hour: h, minute: m));
      }
    }).catchError((_) {});
  }

  Future<void> pick() async {
    if (busy) return;
    final t = await showTimePicker(context: context, initialTime: time ?? const TimeOfDay(hour: 8, minute: 0));
    if (t == null || !mounted) return;
    setState(() => busy = true);
    try {
      await enableBrief(t);
      if (mounted) setState(() => time = t);
    } catch (e) {
      if (mounted) toast(context, e);
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> stop() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await disableBrief();
      if (mounted) setState(() => time = null);
    } catch (e) {
      if (mounted) toast(context, e);
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('ملخص الصبح')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          const Center(child: Orb(size: 96, icon: Icons.wb_sunny, glow: true)),
          const SizedBox(height: 16),
          Text(time == null ? 'مساعدك يتصل بيك كل يوم ويقولك يومك' : 'هتصل بيك كل يوم ${time!.format(context)}',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 20)),
          const SizedBox(height: 16),
          FilledButton(onPressed: busy ? null : pick, child: const Text('اختار الميعاد')),
          if (time != null)
            TextButton(onPressed: busy ? null : stop, child: const Text('وقّف')),
          const Text('وقت المكالمة، تذكيراتك وإجمالي مصاريفك بيتبعتوا لجوجل عشان يقولهم.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: Colors.white60)),
        ]),
      );
}
