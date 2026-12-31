import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'helpers.dart';
import 'store.dart';
import 'theme.dart';

Future<void> addExpense(num amount, String category, String note) => updateList('expenses', (list) {
      list.insert(0, {
        'id': '${DateTime.now().microsecondsSinceEpoch}',
        'amount': amount,
        'category': category,
        'note': note,
        'at': DateTime.now().toIso8601String(),
      });
    });

/// مصاريف الشهر الحالي بس
List<Map<String, dynamic>> thisMonth(List<Map<String, dynamic>> all) {
  final now = DateTime.now();
  return all.where((e) {
    final at = DateTime.tryParse('${e['at'] ?? ''}');
    return at != null && at.year == now.year && at.month == now.month;
  }).toList();
}

double total(List<Map<String, dynamic>> list) =>
    list.fold(0.0, (sum, e) => sum + (num.tryParse('${e['amount']}')?.toDouble() ?? 0.0));

const _prompt = 'استخرج المصاريف من كلام المستخدم (بالمصري). الشكل: '
    '{"items": [{"amount": رقم, "category": "أكل أو مواصلات أو فواتير أو تسوق أو صحة أو تانية", "note": "وصف قصير"}]}. '
    'لو مفيش مبلغ واضح رجّع items فاضية.';

class ExpensesPage extends StatefulWidget {
  const ExpensesPage({super.key});
  @override
  State<ExpensesPage> createState() => _ExpensesPageState();
}

class _ExpensesPageState extends State<ExpensesPage> {
  final input = TextEditingController();
  final recorder = AudioRecorder();
  List<Map<String, dynamic>> all = [];
  bool busy = false, recording = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    input.dispose();
    recorder.dispose();
    super.dispose();
  }

  Future<void> load() async {
    final list = await readList('expenses');
    if (mounted) setState(() => all = list);
  }

  Future<void> run(Future<void> Function() job) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) toast(context, e);
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> save(Map<String, dynamic> reply) async {
    var added = 0;
    for (final item in reply['items'] is List ? reply['items'] as List : const []) {
      if (item is! Map) continue;
      final amount = num.tryParse('${item['amount']}');
      if (amount == null || !amount.isFinite || amount <= 0) continue;
      await addExpense(amount, '${item['category'] ?? 'تانية'}', '${item['note'] ?? ''}');
      added++;
    }
    if (added == 0) throw 'ما لقيتش مبلغ، قول مثلاً: صرفت 50 مواصلات';
    input.clear();
    await load();
  }

  void typed() => run(() async {
        final text = input.text.trim();
        if (text.isNotEmpty) await save(await askJson('$_prompt\n<text>$text</text>'));
      });

  void voice() => run(() async {
        if (!recording) {
          if (!await recorder.hasPermission()) throw 'اسمح باستخدام الميكروفون';
          await recorder.start(const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1),
              path: '${(await getTemporaryDirectory()).path}/expense.wav');
          recording = true;
          return;
        }
        final path = await recorder.stop();
        recording = false;
        if (path == null) return;
        try {
          await save(await askJson('$_prompt\nالكلام في التسجيل ده.', data: await File(path).readAsBytes(), mime: 'audio/wav'));
        } finally {
          File(path).delete().catchError((_) => File(path));
        }
      });

  Future<void> remove(String id) => run(() async {
        await updateList('expenses', (list) => list.removeWhere((e) => e['id'] == id));
        await load();
      });

  @override
  Widget build(BuildContext context) {
    final month = thisMonth(all);
    final sum = total(month);
    final byCategory = <String, double>{};
    for (final e in month) {
      final amount = num.tryParse('${e['amount']}')?.toDouble() ?? 0.0;
      byCategory['${e['category'] ?? 'تانية'}'] = (byCategory['${e['category'] ?? 'تانية'}'] ?? 0.0) + amount;
    }
    return Scaffold(
      appBar: AppBar(title: const Text('مصاريفي')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('الشهر ده: ${sum.toStringAsFixed(0)} جنيه', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        for (final c in byCategory.entries) ...[
          Text('${c.key}: ${c.value.toStringAsFixed(0)}'),
          LinearProgressIndicator(value: sum == 0 ? 0 : c.value / sum, minHeight: 6, color: cyan),
          const SizedBox(height: 8),
        ],
        TextField(
          controller: input,
          onSubmitted: (_) => typed(),
          decoration: InputDecoration(
              labelText: 'صرفت 50 مواصلات...',
              suffixIcon: IconButton(onPressed: busy ? null : typed, icon: const Icon(Icons.check))),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
            onPressed: busy ? null : voice,
            icon: Icon(recording ? Icons.stop : Icons.mic),
            label: Text(recording ? 'وقّف وسجّل' : 'قولها بصوتك')),
        if (busy) const LinearProgressIndicator(),
        for (final e in all.take(50))
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${e['amount']} جنيه · ${e['category']}'),
            subtitle: Text('${e['note']}'),
            trailing: IconButton(tooltip: 'امسح', icon: const Icon(Icons.delete_outline), onPressed: () => remove(e['id'])),
          ),
      ]),
    );
  }
}
