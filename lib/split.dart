import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'bill.dart' show snap;
import 'expenses.dart';
import 'helpers.dart';
import 'ocr.dart' show fixDigits;
import 'theme.dart';

/// اقسم الحساب: صوّر الشيك واختار انتو كام
class SplitPage extends StatefulWidget {
  const SplitPage({super.key});
  @override
  State<SplitPage> createState() => _SplitPageState();
}

class _SplitPageState extends State<SplitPage> {
  final total = TextEditingController();
  int people = 2, tip = 0;
  bool busy = false;

  @override
  void dispose() {
    total.dispose();
    super.dispose();
  }

  Future<void> read(ImageSource source) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final image = await snap(source);
      if (image != null) {
        final j = await askJson('دي صورة شيك مطعم. الشكل: {"total": الإجمالي النهائي المطلوب دفعه رقم}', data: image, mime: 'image/jpeg');
        final value = num.tryParse('${j['total']}');
        if (value == null || !value.isFinite) throw 'ما عرفتش أقرا الإجمالي، اكتبه بإيدك';
        total.text = '$value';
      }
    } catch (e) {
      if (mounted) toast(context, e);
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    // الحساب في التطبيق نفسه مش في الذكاء الاصطناعي، عشان يطلع مظبوط
    // الأرقام العربي والفارسي والفواصل بتتحول لإنجليزي
    final digits = fixDigits(total.text).replaceAll('٫', '.').replaceAll(',', '').trim();
    final bill = double.tryParse(digits) ?? 0;
    final each = bill <= 0 ? 0 : (bill * (100 + tip) / (100 * people)).ceil();
    return Scaffold(
      appBar: AppBar(title: const Text('اقسم الحساب')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        FilledButton.icon(onPressed: busy ? null : () => read(ImageSource.camera), icon: const Icon(Icons.camera_alt), label: const Text('صوّر الشيك')),
        TextButton(onPressed: busy ? null : () => read(ImageSource.gallery), child: const Text('من الصور')),
        if (busy) const LinearProgressIndicator(),
        const SizedBox(height: 8),
        TextField(
            controller: total,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'الإجمالي')),
        const SizedBox(height: 12),
        Row(children: [
          const Text('عددنا', style: TextStyle(fontSize: 16)),
          const Spacer(),
          IconButton(onPressed: people > 1 ? () => setState(() => people--) : null, icon: const Icon(Icons.remove_circle_outline)),
          Text('$people', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          IconButton(onPressed: () => setState(() => people++), icon: const Icon(Icons.add_circle_outline)),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          for (final t in [0, 10, 15])
            ChoiceChip(label: Text(t == 0 ? 'من غير بقشيش' : 'بقشيش $t%'), selected: tip == t, onSelected: (_) => setState(() => tip = t)),
        ]),
        const SizedBox(height: 20),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Text('على كل واحد: $each جنيه', textAlign: TextAlign.center, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: cyan)),
          ),
        ),
        const SizedBox(height: 8),
        TextButton(
            onPressed: bill <= 0
                ? null
                : () async {
                    await addExpense(each, 'أكل', 'نصيبي من الشيك');
                    if (context.mounted) toast(context, 'نصيبك اتسجل');
                  },
            child: const Text('سجّل نصيبي في المصاريف')),
      ]),
    );
  }
}
