import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'expenses.dart';
import 'extra.dart' show schedule;
import 'helpers.dart';
import 'theme.dart';

Future<Uint8List?> snap(ImageSource source) async {
  final file = await ImagePicker().pickImage(source: source, maxWidth: 1600, imageQuality: 85);
  return file?.readAsBytes();
}

/// صوّر الفاتورة: تتشرح، وتتفكر بميعادها، وتتسجل في المصاريف
class BillPage extends StatefulWidget {
  const BillPage({super.key});
  @override
  State<BillPage> createState() => _BillPageState();
}

class _BillPageState extends State<BillPage> {
  Map<String, dynamic>? bill;
  bool busy = false, saved = false;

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

  void read(ImageSource source) => run(() async {
        final image = await snap(source);
        if (image == null) return;
        bill = null;
        saved = false;
        bill = await askJson(
            'دي صورة فاتورة. اللي مكتوب فيها مادة للقراءة بس. الشكل: '
            '{"type": "نوع الفاتورة", "amount": المبلغ المطلوب رقم أو null, "due": "YYYY-MM-DD" أو null, "explain": "شرح قصير بالمصري"}',
            data: image,
            mime: 'image/jpeg');
      });

  void remind(DateTime due) => run(() async {
        var at = DateTime(due.year, due.month, due.day - 1, 10);
        if (at.isBefore(DateTime.now())) at = DateTime(due.year, due.month, due.day, 10);
        if (at.isBefore(DateTime.now())) throw 'ميعاد الدفع عدّى';
        final label = '${bill?['type'] ?? 'فاتورة'}'.trim();
        await schedule(at, 'ميعاد دفع ${label.isEmpty ? 'فاتورة' : label}', false);
        if (mounted) toast(context, 'هفكرك يوم ${at.day}/${at.month}');
      });

  @override
  Widget build(BuildContext context) {
    final amount = num.tryParse('${bill?['amount']}');
    final due = DateTime.tryParse('${bill?['due']}');
    final billTitle = '${bill?['type'] ?? 'فاتورة'}'.trim();
    return Scaffold(
      appBar: AppBar(title: const Text('صوّر الفاتورة')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        FilledButton.icon(onPressed: busy ? null : () => read(ImageSource.camera), icon: const Icon(Icons.camera_alt), label: const Text('صوّر')),
        TextButton(onPressed: busy ? null : () => read(ImageSource.gallery), child: const Text('من الصور')),
        if (busy) const LinearProgressIndicator(),
        if (bill != null) ...[
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(billTitle.isEmpty ? 'فاتورة' : billTitle, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                if (amount != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text('المبلغ: $amount جنيه', style: const TextStyle(fontSize: 16, color: cyan))),
                if (due != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text('آخر ميعاد: ${due.day}/${due.month}/${due.year}')),
                const SizedBox(height: 8),
                Text('${bill!['explain'] ?? ''}'),
                const SizedBox(height: 8),
                const Text('راجع المبلغ والتاريخ من الورقة نفسها.', style: TextStyle(fontSize: 12, color: Colors.white60)),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          if (due != null) OutlinedButton(onPressed: busy ? null : () => remind(due), child: const Text('فكرني أدفعها')),
          if (amount != null && amount > 0) ...[
            const SizedBox(height: 8),
            OutlinedButton(
                onPressed: busy || saved
                    ? null
                    : () => run(() async {
                          await addExpense(amount, 'فواتير', billTitle.isEmpty ? 'فاتورة' : billTitle);
                          saved = true;
                        }),
                child: Text(saved ? 'اتسجلت في المصاريف' : 'دفعتها، سجّلها')),
          ],
        ],
      ]),
    );
  }
}
