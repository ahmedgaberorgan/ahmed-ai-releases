import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'api.dart';
import 'theme.dart';

/// "مفتاح بضغطتين": نفتح صفحة جوجل، المستخدم ينسخ، وإحنا نلقط المفتاح لما يرجع
class Onboarding extends StatefulWidget {
  const Onboarding({super.key, this.asPage = false});
  /// مفتوحة من جوه التطبيق عشان ميزة محتاجة مفتاح، وبتتقفل لوحدها بعد الحفظ
  final bool asPage;
  @override
  State<Onboarding> createState() => _OnboardingState();
}

class _OnboardingState extends State<Onboarding> with WidgetsBindingObserver {
  final field = TextEditingController();
  bool waiting = false, busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    field.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && waiting) fromClipboard();
  }

  // بنقرا الحافظة بس بعد ما المستخدم يدوس على الزرار بنفسه
  Future<void> fromClipboard() async {
    await Future.delayed(const Duration(milliseconds: 400));
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    // أي نص تاني في الحافظة بنتجاهله ومش بنبعته لحد
    if (RegExp(r'^(AIza|AQ\.)[\w\-.]{20,}$').hasMatch(text)) {
      waiting = false;
      await save(text);
    }
  }

  Future<void> save(String key) async {
    if (!mounted || busy || key.isEmpty) return;
    setState(() => busy = true);
    try {
      await saveGeminiKey(key);
      if (mounted && widget.asPage && (ModalRoute.of(context)?.isCurrent ?? false)) Navigator.pop(context);
    } catch (e) {
      if (mounted) toast(context, 'المفتاح ما اشتغلش. $e');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> openGoogle() async {
    waiting = true;
    final ok = await launchUrl(Uri.parse('https://aistudio.google.com/apikey'), mode: LaunchMode.externalApplication);
    if (!ok && mounted) toast(context, 'مقدرتش أفتح المتصفح');
  }

  @override
  Widget build(BuildContext context) {
    Widget step(String n, String text) => ListTile(
          leading: CircleAvatar(backgroundColor: surface, child: Text(n)),
          title: Text(text),
        );
    return Scaffold(
      appBar: widget.asPage ? AppBar() : null,
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(24), children: [
          const Center(child: Orb(size: 96, glow: true)),
          const SizedBox(height: 16),
          Text(widget.asPage ? 'الميزة دي محتاجة مفتاح Gemini مجاني' : 'شغّل مساعدك مجاناً',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          step('1', 'دوس الزرار وادخل بحساب جوجل'),
          step('2', 'دوس Create API key وبعدين انسخه'),
          step('3', 'ارجع للتطبيق، وهو هيلقطه لوحده'),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: busy ? null : openGoogle,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
            icon: const Icon(Icons.open_in_new),
            label: Text(busy ? 'بتأكد من المفتاح...' : 'افتح جوجل'),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: field,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'أو الصقه هنا',
              suffixIcon: IconButton(icon: const Icon(Icons.check), onPressed: () => save(field.text.trim())),
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'لازم يكون سنك 18 سنة أو أكتر. في الباقة المجانية جوجل ممكن تستخدم كلامك لتحسين خدماتها وممكن موظفين يراجعوه، فمتبعتش حاجة سرية.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
        ]),
      ),
    );
  }
}
