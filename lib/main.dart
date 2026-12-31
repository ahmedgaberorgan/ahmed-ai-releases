import 'settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'firebase_options.dart';
import 'account.dart';
import 'extra.dart';
import 'premium.dart';
import 'api.dart';
import 'chat.dart';
import 'onboarding.dart';
import 'tools.dart';
import 'studio.dart';
import 'theme.dart';
import 'share.dart';
import 'coder.dart';
import 'features.dart' show openTab;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const Boot()); // أول شاشة بتترسم فوراً قبل أي تحميل
}

class Boot extends StatefulWidget {
  const Boot({super.key});
  @override
  State<Boot> createState() => _BootState();
}

class _BootState extends State<Boot> {
  String now = 'بنبدأ...';
  final errors = <String>[];
  bool done = false;
  bool _listeningKey = false;

  @override
  void initState() {
    super.initState();
    start();
  }

  void _onKeyChanged() {
    if (!hasKey.value && serverUrl.isEmpty) navigator.currentState?.popUntil((r) => r.isFirst);
  }

  @override
  void dispose() {
    if (_listeningKey) hasKey.removeListener(_onKeyChanged);
    super.dispose();
  }

  Future<bool> step(String name, Future<void> Function() job) async {
    if (mounted) setState(() => now = name);
    try {
      await job().timeout(const Duration(seconds: 10));
      return true;
    } catch (e) {
      errors.add('$name: $e');
      debugPrint('STARTUP $name: $e');
      return false;
    }
  }

  Future<void> start() async {
    // من غير Firebase مفيش تسجيل دخول، فبنقف ونعرض السبب
    if (!await step('Firebase', () async {
      try {
        await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
      } on FirebaseException catch (e) {
        if (e.code != 'duplicate-app') rethrow;
        await Firebase.initializeApp(); // أندرويد شغّله بالفعل، بنستخدم الموجود
      }
    })) {
      if (mounted) setState(() => now = 'التشغيل وقف');
      return;
    }
    // الباقي لو فشل التطبيق يفتح عادي
    await step('App Check', () => FirebaseAppCheck.instance.activate(
        providerAndroid: kDebugMode ? const AndroidDebugProvider() : const AndroidPlayIntegrityProvider()));
    await step('المفتاح', restoreKey);
    await step('التذكيرات', initReminders);
    await step('المتجر', () async {
      initBilling();
      watchAdmin();
    });
    if (!_listeningKey) {
      hasKey.addListener(_onKeyChanged);
      _listeningKey = true;
    }
    askForService = (name) async {
      final context = navigator.currentContext;
      if (context != null) await openKeySetup(context, name);
    };
    try {
      await loadSettings();
    } catch (_) {}
    askForKey = () async {
      await navigator.currentState?.push(MaterialPageRoute(builder: (_) => const Onboarding(asPage: true)));
    };
    if (!mounted) return;
    setState(() => done = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => step2());
  }

  Future<void> step2() async {
    try {
      await openFromLaunch();
    } catch (e) {
      debugPrint('STARTUP launch: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!done) {
      final failed = now == 'التشغيل وقف';
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: appTheme,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Orb(size: 84, glow: true),
                  const SizedBox(height: 20),
                  if (!failed) const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
                  const SizedBox(height: 16),
                  SelectableText([now, ...errors].join('\n\n'), textAlign: TextAlign.center),
                  if (failed) ...[
                    const SizedBox(height: 16),
                    FilledButton(
                        onPressed: () {
                          errors.clear();
                          start();
                        },
                        child: const Text('حاول تاني')),
                  ],
                ]),
              ),
            ),
          ),
        ),
      );
    }
    return MaterialApp(
      navigatorKey: navigator,
      debugShowCheckedModeBanner: false,
      theme: appTheme,
      builder: (_, child) => ValueListenableBuilder(
        valueListenable: fontScale,
        builder: (context, scale, __) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: Directionality(textDirection: TextDirection.rtl, child: child!),
        ),
      ),
      home: Gate(
          child: ValueListenableBuilder(
        valueListenable: hasKey,
        // لو فيه سيرفر بندخل على طول، والمفتاح بيتطلب وقت الحاجة
        builder: (_, ready, __) => ready || serverUrl.isNotEmpty ? const Shell() : const Onboarding(),
      )),
    );
  }
}

final navigator = GlobalKey<NavigatorState>();

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => checkShared());
    openTab.addListener(goToTab);
    armBrief().catchError((e) => debugPrint('BRIEF: $e'));
  }

  @override
  void dispose() {
    openTab.removeListener(goToTab);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void goToTab() {
    final next = openTab.value;
    if (next == null || !mounted) return;
    FocusScope.of(context).unfocus();
    setState(() => tab = next);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) checkShared();
  }

  Future<void> checkShared() async {
    final shared = await takeShared();
    if (shared == null || !mounted) return;
    if (shared['error'] != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${shared['error']}')));
      return;
    }
    // ملف (مش صورة ولا صوت) يروح للبرمجة على طول
    final mime = '${shared['mime'] ?? ''}';
    final isFile = shared['bytes'] != null && !['image/', 'audio/', 'video/'].any(mime.startsWith) && !mime.contains('ogg');
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => isFile ? CoderPage(shared: shared) : SharePage(shared: shared)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        resizeToAvoidBottomInset: false,
        body: IndexedStack(index: tab, children: const [ChatPage(), StudioPage(), ToolsPage(), AccountPage()]),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) {
            FocusScope.of(context).unfocus();
            setState(() => tab = i);
          },
          destinations: const [
            NavigationDestination(icon: Icon(Icons.forum_outlined), selectedIcon: Icon(Icons.forum), label: 'الشات'),
            NavigationDestination(icon: Icon(Icons.graphic_eq), label: 'استوديو الصوت'),
            NavigationDestination(icon: Icon(Icons.construction_outlined), selectedIcon: Icon(Icons.construction), label: 'أدوات'),
            NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person), label: 'حسابي'),
          ],
        ),
      );
}
