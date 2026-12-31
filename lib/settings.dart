import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'account.dart';
import 'api.dart';
import 'onboarding.dart';
import 'theme.dart';

final fontScale = ValueNotifier<double>(1);

Future<void> loadSettings() async {
  try {
    final parsed = double.tryParse(await storage.read(key: 'fontScale') ?? '');
    fontScale.value = (parsed != null && parsed.isFinite ? parsed : 1.0).clamp(0.8, 1.8);
  } catch (_) {
    fontScale.value = 1.0;
  }
}

class _Service {
  const _Service(this.name, this.use, this.page, this.pattern, this.check, this.header);
  final String name, use, page, pattern, check, header;
}

const _services = [
  _Service('Gemini', 'الشات والصور والمكالمة', 'https://aistudio.google.com/apikey', r'^(AIza|AQ\.)[\w\-.]{20,}$', '', ''),
  _Service('Groq', 'تحويل الصوت لنص ورد سريع', 'https://console.groq.com/keys', r'^gsk_\w{20,}$',
      'https://api.groq.com/openai/v1/models', 'Authorization'),
  _Service('OpenRouter', 'موديلات مجانية احتياطية', 'https://openrouter.ai/settings/keys', r'^sk-or-[\w\-]{20,}$',
      'https://openrouter.ai/api/v1/key', 'Authorization'),
  _Service('ElevenLabs', 'الأصوات والدبلجة', 'https://elevenlabs.io/app/settings/api-keys', r'^sk_\w{20,}$',
      'https://api.elevenlabs.io/v1/models', 'xi-api-key'),
];

Future<void> openKeySetup(BuildContext context, String name) => Navigator.push(
    context,
    MaterialPageRoute(
        builder: (_) => name == 'Gemini'
            ? const Onboarding(asPage: true)
            : KeySetup(_services.firstWhere((s) => s.name == name))));

/// الاسم القديم، عشان أي مكان بينادي عليه يفتح الإعدادات
Future<void> editKeys(BuildContext context) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage()));

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    Widget item(IconData icon, String title, Widget page) => ListTile(
          leading: Icon(icon),
          title: Text(title),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => page)),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('الإعدادات')),
      body: ListView(children: [
        item(Icons.person, 'حسابي', const AccountPage()),
        item(Icons.lock, 'الخصوصية', const PrivacyPage()),
        item(Icons.palette, 'المظهر', const LookPage()),
        item(Icons.key, 'المفاتيح', const KeysPage()),
      ]),
    );
  }
}

class LookPage extends StatelessWidget {
  const LookPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('المظهر')),
        body: ValueListenableBuilder(
          valueListenable: fontScale,
          builder: (_, scale, __) => ListView(padding: const EdgeInsets.all(12), children: [
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('معاينة حجم الخط', style: TextStyle(fontSize: 12, color: cyan, fontWeight: FontWeight.bold)),
                  SizedBox(height: 6),
                  Text('أهلاً بيك في مساعدي! ده شكل الخط اللي هيظهر في الشات والأدوات.'),
                ]),
              ),
            ),
            const SizedBox(height: 8),
            for (final e in const {'خط صغير': 0.9, 'خط عادي': 1.0, 'خط كبير': 1.2, 'خط كبير جداً': 1.4}.entries)
              Card(
                child: ListTile(
                  title: Text(e.key),
                  trailing: scale == e.value ? const Icon(Icons.check, color: cyan) : null,
                  onTap: () {
                    fontScale.value = e.value;
                    storage.write(key: 'fontScale', value: '${e.value}').catchError((_) {});
                  },
                ),
              ),
          ]),
        ),
      );
}

class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('الخصوصية')),
        body: ListView(padding: const EdgeInsets.all(20), children: const [
          Text('• مفاتيحك متخزنة مشفرة على موبايلك ومش بتظهر تاني.\n\n'
              '• المحادثات متخزنة على موبايلك.\n\n'
              '• رسايلك وصورك وصوتك والكاميرا ومشاركة الشاشة بتتبعت لخدمات الذكاء الاصطناعي وقت ما تستخدمها.\n\n'
              '• بنسجل إيميلك والبلاغات وعدد الطلبات المرفوضة.\n\n'
              '• تقدر تمسح حسابك من صفحة «حسابي».'),
        ]),
      );
}

class KeysPage extends StatefulWidget {
  const KeysPage({super.key});
  @override
  State<KeysPage> createState() => _KeysPageState();
}

class _KeysPageState extends State<KeysPage> {
  final linked = <String>{};

  @override
  void initState() {
    super.initState();
    refresh();
  }

  /// بنعرف بس إذا كان فيه مفتاح، ومش بنعرضه
  Future<void> refresh() async {
    final found = <String>{};
    for (final s in _services) {
      if ((await storage.read(key: s.name))?.isNotEmpty ?? false) found.add(s.name);
    }
    if (mounted) {
      setState(() => linked
        ..clear()
        ..addAll(found));
    }
  }

  Future<void> unlink(String name) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('تلغي ربط $name؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لا')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('إلغاء الربط')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    name == 'Gemini' ? await forgetGeminiKey() : await storage.delete(key: name);
    await refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('المفاتيح')),
        body: ListView(padding: const EdgeInsets.all(12), children: [
          for (final s in _services)
            Card(
              child: Column(children: [
                ListTile(
                  leading: Icon(linked.contains(s.name) ? Icons.check_circle : Icons.circle_outlined,
                      color: linked.contains(s.name) ? Colors.greenAccent : null),
                  title: Text(s.name),
                  subtitle: Text('${s.use}\n${linked.contains(s.name) ? "مربوط" : "مش مربوط"}'),
                  isThreeLine: true,
                ),
                OverflowBar(children: [
                  if (linked.contains(s.name))
                    TextButton(onPressed: () => unlink(s.name), child: const Text('إلغاء الربط')),
                  FilledButton(
                      onPressed: () async {
                        await openKeySetup(context, s.name);
                        await refresh();
                      },
                      child: const Text('إضافة مفتاح جديد')),
                ]),
                const SizedBox(height: 8),
              ]),
            ),
        ]),
      );
}

/// نفتح صفحة المفتاح، المستخدم ينسخه، ونلقطه لما يرجع
class KeySetup extends StatefulWidget {
  const KeySetup(this.service, {super.key});
  // ignore: library_private_types_in_public_api
  final _Service service;
  @override
  State<KeySetup> createState() => _KeySetupState();
}

class _KeySetupState extends State<KeySetup> with WidgetsBindingObserver {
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
    if (state == AppLifecycleState.resumed && waiting) paste();
  }

  Future<void> paste() async {
    await Future.delayed(const Duration(milliseconds: 400));
    if (!mounted || !waiting) return;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (RegExp(widget.service.pattern).hasMatch(text)) {
      waiting = false;
      await save(text);
    }
  }

  Future<void> save(String key) async {
    if (!mounted || busy || key.isEmpty) return;
    setState(() => busy = true);
    final s = widget.service;
    try {
      final res = await http.get(Uri.parse(s.check),
          headers: {s.header: s.header == 'Authorization' ? 'Bearer $key' : key}).timeout(wait);
      // مفاتيح ElevenLabs المحدودة ممكن ترجع 401 للصلاحيات وهي سليمة
      final limited = s.name == 'ElevenLabs' && res.statusCode == 401 && res.body.contains('missing_permissions');
      if (!limited) decode(res);
      await storage.write(key: s.name, value: key);
      if (mounted) {
        toast(context, 'اتربط ${s.name}');
        if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) toast(context, 'المفتاح ما اشتغلش. ${friendly(e)}');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('مفتاح ${widget.service.name}')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          const Text('1. دوس الزرار وسجل دخول.\n2. اعمل مفتاح جديد وانسخه.\n3. ارجع هنا، وهيتلقط لوحده.'),
          const SizedBox(height: 16),
          FilledButton.icon(
            icon: const Icon(Icons.open_in_new),
            label: Text(busy ? 'بتأكد...' : 'افتح صفحة المفتاح'),
            onPressed: busy
                ? null
                : () async {
                    waiting = true;
                    final ok = await launchUrl(Uri.parse(widget.service.page), mode: LaunchMode.externalApplication);
                    if (!ok) {
                      waiting = false;
                      if (context.mounted) toast(context, 'مقدرتش أفتح المتصفح');
                    }
                  },
          ),
          const SizedBox(height: 16),
          TextField(
            controller: field,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'أو الصقه هنا',
              suffixIcon: IconButton(
                tooltip: 'حفظ المفتاح',
                icon: const Icon(Icons.check),
                onPressed: busy ? null : () => save(field.text.trim()),
              ),
            ),
          ),
        ]),
      );
}
