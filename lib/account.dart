import 'dart:async';
import 'extra.dart' show cancelAllNotes;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'api.dart';
import 'audio_api.dart' show hasVoice, deleteVoice;
import 'theme.dart';
import 'package:flutter/foundation.dart';
import 'premium.dart';
import 'dart:io';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:path_provider/path_provider.dart';

final _db = FirebaseFirestore.instance;
String? get _uidOrNull => FirebaseAuth.instance.currentUser?.uid;
DocumentReference<Map<String, dynamic>>? get _meOrNull {
  final uid = _uidOrNull;
  return uid == null ? null : _db.doc('users/$uid');
}

StreamSubscription<User?>? _adminSub;

/// المشرف مفتوح له كل حاجة، ولما يخرج القفل بيرجع
void watchAdmin() {
  _adminSub?.cancel();
  _adminSub = FirebaseAuth.instance.authStateChanges().listen((user) async {
    final uid = user?.uid;
    var admin = false;
    try {
      admin = uid != null && (await _db.doc('admins/$uid').get()).exists;
    } catch (_) {}
    // لو المستخدم غيّر حسابه أو خرج أثناء القراءة، نتجاهل النتيجة القديمة
    if (FirebaseAuth.instance.currentUser?.uid != uid) return;
    premium.value = kDebugMode || admin || purchaseToken != null;
  });
}

// لو google-services.json فيه web client مش محتاج تحط حاجة هنا
const _clientId = String.fromEnvironment('GOOGLE_CLIENT_ID');
Future<void>? _google;
Future<void> _initGoogle() => _google ??= GoogleSignIn.instance
    .initialize(serverClientId: _clientId == '' ? null : _clientId)
    .catchError((Object e) {
      _google = null;
      throw e;
    });

Future<OAuthCredential> _googleCredential() async {
  await _initGoogle();
  final account = await GoogleSignIn.instance.authenticate();
  return GoogleAuthProvider.credential(idToken: account.authentication.idToken);
}

/// وإحنا بنمسح الحساب، ممنوع الـ Gate يعمل مستند المستخدم تاني
bool _deleting = false;

Future<void> logOut() async {
  // كل خطوة لوحدها: لو واحدة فشلت لازم الخروج يكمّل برضه
  Future<void> attempt(Future<void> Function() job) async {
    try {
      await job();
    } catch (e) {
      debugPrint('LOGOUT: $e');
    }
  }

  await attempt(forgetGeminiKey); // عشان اللي يدخل بعدك ما يستخدمش مفتاحك أو صوتك
  for (final k in ['Groq', 'OpenRouter', 'ElevenLabs', 'voiceId', 'selectedModel']) {
    await attempt(() => storage.delete(key: k));
  }
  purchaseToken = null;
  premium.value = kDebugMode;
  await attempt(cancelAllNotes);
  await attempt(() async {
    await _initGoogle();
    await GoogleSignIn.instance.signOut(); // عشان يقدر يختار حساب تاني
  });
  await FirebaseAuth.instance.signOut();
}

/// رسالة مفهومة لأخطاء الدخول. null يعني المستخدم قفل النافذة بنفسه
String? authError(Object e) {
  const setup = 'راجع في Firebase: بصمة SHA-1 و SHA-256 للنسخة دي، واسم الحزمة، وملف google-services.json';
  if (e is GoogleSignInException) {
    final why = e.description ?? '';
    switch (e.code) {
      case GoogleSignInExceptionCode.canceled:
        // جوجل بترجع "لغى" كمان لما الإعدادات غلط، فمينفعش نسكت
        if (why.toLowerCase().contains('cancelled by user')) return null;
        return 'الدخول ما كملش. لو اخترت حساب ومحصلش حاجة: $setup\n$why';
      case GoogleSignInExceptionCode.clientConfigurationError:
      case GoogleSignInExceptionCode.providerConfigurationError:
        return 'إعدادات دخول جوجل ناقصة. $setup\n$why';
      case GoogleSignInExceptionCode.interrupted:
      case GoogleSignInExceptionCode.uiUnavailable:
        return 'الدخول اتقطع، جرّب تاني';
      default:
        return 'دخول جوجل فشل. اتأكد إن فيه حساب جوجل على الموبايل و Google Play Services متحدّث\n${e.code.name} $why';
    }
  }
  if (e is FirebaseAuthException) {
    return switch (e.code) {
      'network-request-failed' => 'مفيش اتصال بالإنترنت، جرّب تاني',
      'user-disabled' => 'الحساب ده متوقف',
      'operation-not-allowed' => 'فعّل Google من Firebase > Authentication > Sign-in method',
      'user-mismatch' => 'لازم تختار نفس الحساب اللي داخل بيه',
      'too-many-requests' => 'محاولات كتير، استنى شوية',
      _ => 'الدخول فشل: ${e.code} ${e.message ?? ''}',
    };
  }
  return '$e';
}

/// بيتسجل لما الذكاء الاصطناعي يرفض طلب (من غير ما نخزن نص المحادثة)
Future<void> flagUser() async {
  try {
    final me = _meOrNull;
    if (me != null) await me.update({'flags': FieldValue.increment(1)});
  } catch (_) {}
}

class Gate extends StatefulWidget {
  const Gate({super.key, required this.child});
  final Widget child;

  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  String? _docUid;
  String? _creatingUid;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _doc;
  Object? _createError;

  /// اتصال واحد بمستند المستخدم، مش واحد جديد مع كل رسم
  Stream<DocumentSnapshot<Map<String, dynamic>>> _docOf(String uid) {
    if (_docUid != uid) {
      _docUid = uid;
      _creatingUid = null;
      _createError = null;
      _doc = _db.doc('users/$uid').snapshots(includeMetadataChanges: true);
    }
    return _doc!;
  }

  void _ensureUserDoc(DocumentSnapshot<Map<String, dynamic>> snap, User user) {
    if (_creatingUid == user.uid || _deleting) return;
    final email = user.email;
    if (email == null || email.isEmpty) {
      _creatingUid = user.uid;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _createError = 'الحساب مفيهوش إيميل، ادخل بحساب جوجل تاني');
      });
      return;
    }
    _creatingUid = user.uid;
    snap.reference.set({'email': email, 'banned': false, 'flags': 0}).catchError((Object e) {
      if (mounted) {
        setState(() {
          _creatingUid = null;
          _createError = e;
        });
      }
    });
  }

  Widget _problem(Object error) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SelectableText('مشكلة في قاعدة البيانات: $error'),
              FilledButton(
                  onPressed: () => setState(() {
                        _docUid = null;
                        _creatingUid = null;
                        _createError = null;
                      }),
                  child: const Text('حاول تاني')),
              const TextButton(onPressed: logOut, child: Text('خروج')),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => StreamBuilder(
        stream: FirebaseAuth.instance.userChanges(),
        initialData: FirebaseAuth.instance.currentUser, // من غير ومضة شاشة الدخول
        builder: (_, auth) {
          final user = auth.data;
          // أي حساب مش متأكد (القديم بالإيميل) يدخل بجوجل
          if (user == null || !user.emailVerified) {
            _docUid = null;
            _creatingUid = null;
            _createError = null;
            return const Login();
          }
          return StreamBuilder(
            key: ValueKey(user.uid),
            stream: _docOf(user.uid),
            builder: (context, doc) {
              if (doc.hasError) return _problem(doc.error!);
              if (_createError != null) return _problem(_createError!);
              final snap = doc.data;
              // المكان الوحيد اللي بيعمل مستند المستخدم
              if (snap != null && !snap.exists && !snap.metadata.isFromCache && !_deleting) {
                _ensureUserDoc(snap, user);
              }
              final data = snap?.data();
              if (data == null) return const _Waiting();
              if (data['banned'] == true) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                });
                return const Scaffold(
                  body: Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text('حسابك موقوف لمخالفة شروط الاستخدام'),
                      TextButton(onPressed: logOut, child: Text('خروج')),
                    ]),
                  ),
                );
              }
              return widget.child;
            },
          );
        },
      );
}

/// بدل ما التطبيق يفضل يلف للأبد من غير نت، نقول السبب ونسيب مخرج
class _Waiting extends StatelessWidget {
  const _Waiting();

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: FutureBuilder(
            future: Future.delayed(const Duration(seconds: 8), () => true),
            builder: (_, slow) => Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              if (slow.data == true) ...[
                const Padding(padding: EdgeInsets.all(16), child: Text('الاتصال بطيء، اتأكد من الإنترنت')),
                const TextButton(onPressed: logOut, child: Text('خروج')),
              ],
            ]),
          ),
        ),
      );
}

class Login extends StatefulWidget {
  const Login({super.key});
  @override
  State<Login> createState() => _LoginState();
}

class _LoginState extends State<Login> {
  String error = '';
  bool busy = false;

  Future<void> go() async {
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final auth = FirebaseAuth.instance;
      final cred = await auth.signInWithCredential(await _googleCredential());
      if (cred.user != null && !cred.user!.emailVerified && mounted) {
        setState(() => error = 'لازم تدخل بحساب جوجل مأكد إيميله');
      }
      InAppPurchase.instance.restorePurchases().catchError((_) {});
    } catch (e) {
      debugPrint('LOGIN: $e');
      if (mounted) setState(() => error = authError(e) ?? '');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(24), children: [
            const Center(child: Orb(size: 96, glow: true)),
            const SizedBox(height: 24),
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
              onPressed: busy ? null : go,
              icon: const Icon(Icons.login),
              label: Text(busy ? 'بندخلك...' : 'الدخول بحساب جوجل'),
            ),
            if (error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: SelectableText(error)),
            const SizedBox(height: 16),
            const Text('بنسجل إيميلك وعدد الطلبات المرفوضة والبلاغات اللي بتبعتها', textAlign: TextAlign.center),
          ]),
        ),
      );
}

class AccountPage extends StatefulWidget {
  const AccountPage({super.key});
  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final report = TextEditingController();
  bool sending = false;
  bool deleting = false;
  late final Future<bool> isAdmin = _checkAdmin();

  Future<bool> _checkAdmin() async {
    final uid = _uidOrNull;
    if (uid == null) return false;
    try {
      return (await _db.doc('admins/$uid').get()).exists;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    report.dispose();
    super.dispose();
  }

  Future<void> send() async {
    if (sending) return;
    final uid = _uidOrNull;
    final text = report.text.trim();
    if (uid == null || text.isEmpty || text.length > 500) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => sending = true);
    try {
      await _db.collection('reports').add({'uid': uid, 'text': text, 'at': FieldValue.serverTimestamp()});
      report.clear();
      messenger.showSnackBar(const SnackBar(content: Text('البلاغ اتبعت')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('البلاغ ما اتبعتش: $e')));
    }
    if (mounted) setState(() => sending = false);
  }

  Future<void> deleteAccount() async {
    if (deleting) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تمسح حسابك ومحادثاتك نهائياً؟'),
        content: const Text('هنطلب منك تختار حساب جوجل تاني للتأكيد'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لا')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('امسح')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final user = FirebaseAuth.instance.currentUser;
    final me = _meOrNull;
    if (user == null || me == null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => deleting = true);
    var docDeleted = false;
    try {
      await user.reauthenticateWithCredential(await _googleCredential());
      _deleting = true;
      // نسخة الصوت متخزنة عند ElevenLabs، ولازم تتمسح قبل ما المفتاح يتمسح
      try {
        if (await hasVoice()) await deleteVoice();
      } catch (_) {
        messenger.showSnackBar(const SnackBar(content: Text('نسخة صوتك ما اتمسحتش، امسحها من موقع ElevenLabs')));
      }
      final root = (await getApplicationDocumentsDirectory()).path;
      await me.delete();
      docDeleted = true;
      await user.delete();
      // الملفات بتتمسح بعد ما الحساب يتمسح فعلاً، عشان لو فشل محادثاتك ما تضيعش
      for (final name in ['data_${user.uid}', 'chats_${user.uid}', 'projects_${user.uid}', 'studio']) {
        final dir = Directory('$root/$name');
        if (await dir.exists()) await dir.delete(recursive: true);
      }
      await logOut();
    } catch (e) {
      final why = authError(e);
      if (why != null) messenger.showSnackBar(SnackBar(content: Text(why)));
      // المستند اتمسح والحساب لأ: نخرج، ويتعمل تاني في الدخول الجاي
      if (docDeleted && FirebaseAuth.instance.currentUser != null) await logOut();
    } finally {
      _deleting = false;
      if (mounted) setState(() => deleting = false);
    }
  }

  Future<void> _toggleBan(DocumentReference<Map<String, dynamic>> ref, bool banned) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.update({'banned': banned});
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('مقدرتش أعدّل حالة الحساب: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    return Scaffold(
      appBar: AppBar(title: const Text('حسابي')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (user != null)
          Card(
            margin: const EdgeInsets.only(bottom: 16),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                const Orb(size: 52, icon: Icons.person),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      (user.displayName?.trim().isNotEmpty ?? false) ? user.displayName! : 'مستخدم مساعدي',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (user.email != null)
                      Text(user.email!, style: const TextStyle(fontSize: 13, color: Colors.white70), overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 6),
                    ValueListenableBuilder<bool>(
                      valueListenable: premium,
                      builder: (_, isPro, __) => Wrap(spacing: 8, children: [
                        Chip(
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(isPro ? Icons.workspace_premium : Icons.auto_awesome, size: 16, color: cyan),
                          label: Text(isPro ? 'نسخة مميزة' : 'نسخة مجانية', style: const TextStyle(fontSize: 12)),
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable: hasKey,
                          builder: (_, linked, __) => Chip(
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(linked ? Icons.key : Icons.cloud_outlined, size: 16, color: linked ? Colors.greenAccent : Colors.white54),
                            label: Text(linked ? 'مفتاح Gemini مربوط' : 'وضع السيرفر المجاني', style: const TextStyle(fontSize: 12)),
                          ),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ]),
            ),
          ),
        TextField(controller: report, maxLength: 500, maxLines: 3, decoration: const InputDecoration(labelText: 'بلّغ عن رد أو محتوى غير لائق')),
        const SizedBox(height: 8),
        FilledButton(onPressed: sending ? null : send, child: Text(sending ? 'بيتبعت...' : 'إرسال البلاغ')),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          TextButton.icon(onPressed: deleting ? null : logOut, icon: const Icon(Icons.logout), label: const Text('تسجيل خروج')),
          TextButton.icon(
              onPressed: deleting ? null : deleteAccount,
              icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
              label: Text(deleting ? 'بيتمسح...' : 'مسح حسابي', style: const TextStyle(color: Colors.redAccent))),
        ]),
        FutureBuilder(
          future: isAdmin,
          builder: (context, a) => a.data != true
              ? const SizedBox()
              : Column(children: [
                    const Text('المستخدمين'),
                    StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: _db.collection('users').orderBy('flags', descending: true).limit(100).snapshots(),
                      builder: (_, s) {
                        if (s.hasError) return Text('مشكلة في تحميل المستخدمين: ${s.error}');
                        final myUid = _uidOrNull;
                        return Column(children: [
                          for (final u in s.data?.docs ?? const <QueryDocumentSnapshot<Map<String, dynamic>>>[])
                            SwitchListTile(
                              title: Text('${u.data()['email'] ?? u.id}'),
                              subtitle: Text('مخالفات: ${u.data()['flags'] ?? 0} (شغّل المفتاح للحظر)'),
                              value: u.data()['banned'] == true,
                              onChanged: u.id == myUid ? null : (v) => _toggleBan(u.reference, v),
                            ),
                        ]);
                      },
                    ),
                    const Text('البلاغات'),
                    StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: _db.collection('reports').orderBy('at', descending: true).limit(50).snapshots(),
                      builder: (_, s) {
                        if (s.hasError) return Text('مشكلة في تحميل البلاغات: ${s.error}');
                        return Column(children: [
                          for (final r in s.data?.docs ?? const <QueryDocumentSnapshot<Map<String, dynamic>>>[])
                            ListTile(
                              title: Text('${r.data()['text'] ?? ''}'),
                              subtitle: Text('${r.data()['uid'] ?? ''}'),
                            ),
                        ]);
                      },
                    ),
                  ]),
          ),
        ]),
      );
  }
}
