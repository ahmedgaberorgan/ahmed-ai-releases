import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'ai.dart';
import 'api.dart';
import 'premium.dart' show purchaseToken;
import 'free.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams;
import 'settings.dart';
import 'history.dart';
import 'live.dart';
import 'see.dart';
import 'theme.dart';
import 'bill.dart';
import 'brief.dart';
import 'coder.dart';
import 'extra.dart' show ExtraPage, Part;
import 'expenses.dart';
import 'scam.dart';
import 'share.dart';
import 'split.dart';

enum Mode {
  chat('اكتب رسالتك', Icons.chat, ''),
  web('ابحث في الويب', Icons.public, ''),
  draw('اوصف الصورة', Icons.brush, ''),
  summary('الصق النص للتلخيص', Icons.short_text, 'لخّص النص ده في نقط:\n'),
  translate('الصق النص للترجمة', Icons.translate, 'ترجم للعربي، ولو عربي ترجم للإنجليزي:\n');

  const Mode(this.hint, this.icon, this.prefix);
  final String hint, prefix;
  final IconData icon;
}

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final input = TextEditingController();
  final scroll = ScrollController();
  final recorder = AudioRecorder();
  Convo convo = Convo.empty();
  List<Convo> convos = [];
  List<Msg> get chat => convo.messages;
  String model = 'auto';
  Mode mode = Mode.chat;
  Uint8List? image;
  bool busy = false, recording = false;
  String partial = ''; // الرد وهو بيتكتب
  Convo? replying; // المحادثة اللي مستنية رد
  Stopper? stopper;
  String? lastError; // آخر خطأ حصل عشان نعرضه للمستخدم من غير ما نمسح رسالته
  Convo? errorConvo;

  @override
  void initState() {
    super.initState();
    loadConvos().then((list) {
      if (mounted) setState(() => convos = list);
    });
  }

  /// يحفظ المحادثة ويطلعها أول القايمة
  Future<void> keep(Convo c) async {
    if (!mounted) return;
    setState(() {
      convos.removeWhere((x) => x.id == c.id);
      convos.insert(0, c);
    });
    await saveConvo(c);
  }

  Future<void> run(Future<void> Function() job) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) {
        final why = friendly(e);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(why),
          duration: const Duration(seconds: 15),
          action: SnackBarAction(label: 'انسخ', onPressed: () => Clipboard.setData(ClipboardData(text: why))),
        ));
      }
    }
    if (mounted) setState(() => busy = false);
  }

  /// المحادثة بتبدأ من فوق، وبننزل لآخر رسالة
  void toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) {
          scroll.animateTo(scroll.position.maxScrollExtent,
              duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
        }
      });

  void send() => run(() async {
        final typed = input.text.trim();
        final attached = image;
        if (typed.isEmpty && attached == null) return;
        final msg = Msg(true, '${mode.prefix}${typed.isEmpty ? 'حلّل الصورة دي' : typed}', image: attached);
        // رسالتك بتظهر فوراً قبل ما الرد ييجي
        final c = convo; // لو المستخدم فتح محادثة تانية، الرد يروح لمكانه الصح
        setState(() {
          c.messages.add(msg);
          input.clear();
          image = null;
          lastError = null;
          errorConvo = null;
        });
        if (c == convo) toEnd();
        await keep(c); // رسالتك تتحفظ حتى لو التطبيق اتقفل وإحنا مستنيين
        try {
          await answer(c, web: mode == Mode.web, draw: mode == Mode.draw, remind: mode == Mode.chat);
          // رسم صورة مرة واحدة، وبعدها نرجع للشات العادي
          if (mounted && mode == Mode.draw) setState(() => mode = Mode.chat);
        } catch (e) {
          // لو المستخدم وقّف الرد بنفسه قبل ما كلام يوصل، نرجّع الرسالة لمربع الكتابة
          if ('$e' == 'وقفت الرد') {
            c.messages.remove(msg);
            if (c == convo && mounted) {
              setState(() {
                input.text = typed;
                input.selection = TextSelection.collapsed(offset: typed.length);
                image = attached;
              });
            }
            if (c.messages.isEmpty) {
              await deleteConvo(c);
              if (mounted) setState(() => convos.removeWhere((x) => x.id == c.id));
            } else {
              await keep(c);
            }
            return;
          }
          // في أي خطأ تاني (زي 503 أو تأخير)، الرسالة تفضل موجودة ونعرض زرار إعادة المحاولة
          if (mounted) {
            setState(() {
              lastError = friendly(e);
              errorConvo = c;
            });
            if (c == convo) toEnd();
          }
          rethrow;
        }
      });

  /// يعيد محاولة آخر رسالة من غير ما يمسحها أو يكررها
  void retryLast() => run(() async {
        final c = convo;
        if (c.messages.isEmpty || !c.messages.last.user) return;
        setState(() {
          lastError = null;
          errorConvo = null;
        });
        try {
          await answer(c, web: mode == Mode.web, draw: mode == Mode.draw, remind: mode == Mode.chat);
        } catch (e) {
          if (mounted && '$e' != 'وقفت الرد') {
            setState(() {
              lastError = friendly(e);
              errorConvo = c;
            });
            if (c == convo) toEnd();
          }
          rethrow;
        }
      });

  Future<void> answer(Convo c, {bool web = false, bool draw = false, bool remind = false}) async {
    final stop = Stopper();
    final nonStreaming = draw ||
        model == 'groq' ||
        model == 'router' ||
        (purchaseToken != null && (web || model == 'auto' || model == 'gemini-3.8-flash'));
    setState(() {
      replying = c;
      // الإيقاف شغال بس مع الردود اللي بتيجي حتة حتة
      stopper = nonStreaming ? null : stop;
      partial = '';
    });
    try {
      final reply = await ask([...c.messages], model: model, web: web, draw: draw, remind: remind, stop: stop, onText: (t) {
        if (!mounted) return;
        // بننزل مع الكلام بس لو المستخدم واقف تحت، مش طالع يقرا
        final atEnd = scroll.hasClients && scroll.position.maxScrollExtent - scroll.offset < 80;
        setState(() => partial = t);
        if (atEnd && c == convo) toEnd();
      });
      // لو وقّف قبل ما أي كلام يوصل، رسالته بترجع لمربع الكتابة
      if (reply.text.isEmpty && reply.image == null) throw 'وقفت الرد';
      c.messages.add(reply);
      await keep(c);
      if (c == convo) toEnd();
    } finally {
      if (mounted) {
        setState(() {
          replying = null;
          stopper = null;
          partial = '';
        });
      } else {
        replying = null;
        stopper = null;
        partial = '';
      }
    }
  }

  /// يعيد آخر رد، ولو فشل الرد القديم بيرجع
  void regenerate() => run(() async {
        final c = convo;
        if (c.messages.isEmpty) return;
        final old = c.messages.last.user ? null : c.messages.removeLast();
        setState(() {});
        try {
          await answer(c, web: mode == Mode.web, remind: mode == Mode.chat);
        } catch (_) {
          if (old != null) c.messages.add(old);
          rethrow;
        }
      });

  Future<void> pick(ImageSource source) => run(() async {
        final file = await ImagePicker().pickImage(source: source, maxWidth: 1280, imageQuality: 80);
        if (file == null) return;
        final bytes = await file.readAsBytes();
        if (mounted) {
          setState(() {
            image = bytes;
            mode = Mode.chat;
          });
        }
      });

  /// إملاء: سجّل وحوّل الكلام لنص
  Future<void> dictate() => run(() async {
        if (!recording) {
          if (!await recorder.hasPermission()) throw 'اسمح باستخدام الميكروفون';
          final dir = await getTemporaryDirectory();
          await recorder.start(const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1),
              path: '${dir.path}/voice.wav');
          if (mounted) setState(() => recording = true);
        } else {
          final path = await recorder.stop();
          if (mounted) {
            setState(() => recording = false);
          } else {
            recording = false;
          }
          if (path != null) {
            try {
              final said = await transcribe(path);
              if (mounted && said.isNotEmpty) {
                input.text = '${input.text} $said'.trim();
                input.selection = TextSelection.collapsed(offset: input.text.length);
              }
            } finally {
              File(path).delete().catchError((_) => File(path));
            }
          }
        }
      });

  Future<void> call() async {
    if (busy) return;
    if (recording) {
      await recorder.stop();
      recording = false;
    }
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    // كلام المكالمة بيرجع مكتوب ويتضاف للشات
    final c = convo;
    final log = await Navigator.push<List<Msg>>(context, MaterialPageRoute(builder: (_) => const LivePage()));
    if (mounted && log != null && log.isNotEmpty) {
      c.messages.addAll(log);
      await keep(c);
      toEnd();
    }
  }

  void go(Widget page) => Navigator.push(context, MaterialPageRoute(builder: (_) => page));

  void menu() => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (ctx) {
          Widget item(IconData icon, String title, VoidCallback action) => InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () {
                  Navigator.pop(ctx);
                  action();
                },
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Orb(size: 48, icon: icon),
                  const SizedBox(height: 8),
                  Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
                ]),
              );
          void set(Mode m) => setState(() => mode = m);
          return SafeArea(
            child: GridView.count(
              shrinkWrap: true,
              crossAxisCount: 3,
              padding: const EdgeInsets.all(12),
              children: [
                item(Icons.photo, 'تحليل صورة', () => pick(ImageSource.gallery)),
                item(Icons.camera_alt, 'الكاميرا', () => pick(ImageSource.camera)),
                item(Mode.draw.icon, 'توليد صورة', () => set(Mode.draw)),
                item(Mode.web.icon, 'بحث في الويب', () => set(Mode.web)),
                item(Mode.summary.icon, 'تلخيص', () => set(Mode.summary)),
                item(Mode.translate.icon, 'ترجمة', () => set(Mode.translate)),
                item(Icons.reply_all, 'رد بدالي', () => go(const SharePage())),
                item(Icons.shield, 'كاشف النصب', () => go(const ScamPage())),
                item(Icons.accessibility_new, 'مساعدة المكفوفين (مشي)', () => go(const LivePage(assist: 'walk'))),
                item(Icons.visibility, 'إيه قدامي واقرالي', () => go(const SeePage())),
                item(Icons.search, 'فين الحاجة؟', () => go(const LivePage(assist: 'find'))),
                item(Icons.account_balance_wallet, 'مصاريفي', () => go(const ExpensesPage())),
                item(Icons.receipt_long, 'صوّر فاتورة', () => go(const BillPage())),
                item(Icons.call_split, 'اقسم الحساب', () => go(const SplitPage())),
                item(Icons.wb_sunny, 'ملخص الصبح', () => go(const BriefPage())),
                item(Icons.movie, 'المونتاج', () => go(const ExtraPage(Part.montage))),
                item(Icons.video_call, 'فيديو من وصف', () => go(const ExtraPage(Part.video))),
                item(Icons.alarm, 'تذكير ومكالمة', () => go(const ExtraPage(Part.remind))),
                item(Icons.school, 'تدريب ومذاكرة', () => go(const ExtraPage(Part.learn))),
                item(Icons.code, 'البرمجة', () => go(const CoderPage())),
              ],
            ),
          );
        },
      );

  void open(Convo c) {
    Navigator.pop(context); // اقفل القايمة
    setState(() => convo = c);
    toEnd();
  }

  // في العربي الـ drawer بيفتح من اليمين
  Widget drawer() {
    return Drawer(
      backgroundColor: surface,
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: () => open(Convo.empty()),
              icon: const Icon(Icons.add),
              label: const Text('محادثة جديدة'),
            ),
          ),
          Expanded(
            child: ListView(children: [
              for (final c in convos)
                ListTile(
                  selected: c.id == convo.id,
                  title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${c.updated.day}/${c.updated.month}/${c.updated.year}', style: const TextStyle(fontSize: 11)),
                  onTap: () => open(c),
                  trailing: IconButton(
                    tooltip: 'امسح المحادثة',
                    icon: const Icon(Icons.delete_outline, size: 20),
                    onPressed: busy ? null : () => confirmDelete(c),
                  ),
                ),
            ]),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.settings),
            title: const Text('الإعدادات'),
            onTap: () {
              Navigator.pop(context);
              editKeys(this.context);
            },
          ),
        ]),
      ),
    );
  }

  Future<void> confirmDelete(Convo c) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تمسح المحادثة؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('لا')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('امسح')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await deleteConvo(c);
    if (mounted) {
      setState(() {
        convos.removeWhere((x) => x.id == c.id);
        if (convo.id == c.id) convo = Convo.empty();
      });
    }
  }

  Widget modelPicker() => PopupMenuButton<String>(
        initialValue: model,
        onSelected: (v) => setState(() => model = v),
        itemBuilder: (_) => [for (final m in models) PopupMenuItem(value: m['id'], child: Text(m['label']))],
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: Text(models.firstWhere((m) => m['id'] == model, orElse: () => models.first)['label'],
                overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
          ),
          const Icon(Icons.expand_more),
        ]),
      );

  Widget bubble(Msg m, {bool live = false}) {
    final body = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: m.user ? const LinearGradient(colors: [Color(0xFF7C3AED), Color(0xFF4F46E5)]) : null,
        color: m.user ? null : surface,
        border: m.user ? null : Border.all(color: Colors.white10),
        borderRadius: BorderRadiusDirectional.only(
          topStart: Radius.circular(m.user ? 4 : 20),
          topEnd: Radius.circular(m.user ? 20 : 4),
          bottomStart: const Radius.circular(20),
          bottomEnd: const Radius.circular(20),
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        if (m.image != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.memory(m.image!, height: 220)),
          ),
        if (m.text.isNotEmpty) m.user ? Text(m.text) : SelectionArea(
              child: GptMarkdown(m.text,
                  textDirection: RegExp(r'[\u0600-\u06FF]').hasMatch(m.text) ? TextDirection.rtl : TextDirection.ltr)),
        if (!m.user && !live)
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (m.by != null) Text(m.by!, style: const TextStyle(fontSize: 11, color: Colors.white38)),
            IconButton(
              tooltip: 'نسخ',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              icon: const Icon(Icons.copy),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: m.text));
                toast(context, 'اتنسخ');
              },
            ),
            IconButton(
              tooltip: 'مشاركة',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              icon: const Icon(Icons.share),
              onPressed: m.text.isEmpty ? null : () => SharePlus.instance.share(ShareParams(text: m.text)),
            ),
            if (chat.length > 1 &&
                identical(m, chat.last) &&
                chat[chat.length - 2].user &&
                m.image == null &&
                !m.text.contains('ظبطت') &&
                !m.text.contains('فتحتلك'))
              IconButton(
                tooltip: 'رد تاني',
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                icon: const Icon(Icons.refresh),
                onPressed: busy ? null : regenerate,
              ),
          ]),
      ]),
    );
    return Padding(
      padding: EdgeInsetsDirectional.only(bottom: 14, start: m.user ? 0 : 24, end: m.user ? 48 : 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: m.user ? MainAxisAlignment.start : MainAxisAlignment.end,
        children: m.user
            ? [Flexible(child: body)]
            // المساعد على الشمال، وأنت على اليمين
            : [Flexible(child: body), const SizedBox(width: 8), const Orb(size: 30)],
      ),
    );
  }

  Widget welcome() {
    Widget card(IconData icon, String title, VoidCallback onTap) => Card(
          color: surface,
          child: ListTile(leading: Icon(icon, color: cyan), title: Text(title), onTap: onTap),
        );
    return ListView(padding: const EdgeInsets.all(20), children: [
      Center(
        child: Semantics(
          button: true,
          label: 'ابدأ مكالمة صوتية مباشرة',
          child: Orb(size: 96, icon: Icons.mic, glow: true, onTap: call),
        ),
      ),
      const SizedBox(height: 16),
      const Text('دوس وكلّمني', textAlign: TextAlign.center, style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
      const SizedBox(height: 24),
      for (final s in const [
        (Icons.mail_outline, 'اكتبلي رسالة اعتذار للمدير', 'اكتبلي رسالة اعتذار قصيرة ومحترمة للمدير عن التأخير'),
        (Icons.restaurant, 'أطبخ إيه النهارده؟', 'اقترح عليا 3 أكلات سريعة للنهارده'),
      ])
        card(s.$1, s.$2, () {
          mode = Mode.chat;
          input.text = s.$3;
          send();
        }),
      card(Icons.brush, 'ارسملي صورة', () => setState(() => mode = Mode.draw)),
      card(Icons.image_search, 'حلّل صورة', () => pick(ImageSource.gallery)),
      card(Icons.public, 'دوّر في الويب', () => setState(() => mode = Mode.web)),
      const Padding(
        padding: EdgeInsets.only(top: 12),
        child: Text('متبعتش حاجة سرية: كلامك بيتبعت لخدمات ذكاء اصطناعي خارجية',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Colors.white38)),
      ),
    ]);
  }

  final inputFocus = FocusNode();

  /// المسافة اللي الكيبورد مغطيها من الشات، بس والمؤشر في خانة الرسالة.
  /// بنطرح ارتفاع الشريط اللي تحت (80 + حافة الموبايل) لأن الشات أصلاً فوقه.
  double keyboardGap(BuildContext context) {
    if (!inputFocus.hasFocus) return 0;
    final view = View.of(context);
    final bar = 80 + view.viewPadding.bottom / view.devicePixelRatio;
    final gap = MediaQuery.viewInsetsOf(context).bottom - bar;
    return gap > 0 ? gap : 0;
  }

  @override
  void dispose() {
    stopper?.stop();
    inputFocus.dispose();
    recorder.dispose();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: false,
      drawer: drawer(),
      appBar: AppBar(
        title: modelPicker(),
        actions: [
          IconButton(tooltip: 'محادثة جديدة', onPressed: () => setState(() => convo = Convo.empty()), icon: const Icon(Icons.add_comment_outlined)),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: chat.isEmpty
              ? welcome()
              : ListView(controller: scroll, padding: const EdgeInsets.all(12), children: [
                  for (final m in chat) bubble(m),
                  if (replying == convo && partial.isNotEmpty)
                    bubble(Msg(false, partial), live: true)
                  else if (busy && replying == convo)
                    const Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
                    ),
                  if (lastError != null && errorConvo == convo)
                    Card(
                      color: const Color(0xFF3B1D2A),
                      margin: const EdgeInsets.only(top: 4, bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(lastError!, style: const TextStyle(color: Color(0xFFFFB4C2), fontSize: 13)),
                          const SizedBox(height: 8),
                          Row(children: [
                            TextButton.icon(
                              onPressed: busy ? null : retryLast,
                              icon: const Icon(Icons.refresh, size: 16),
                              label: const Text('جرّب تاني'),
                            ),
                            TextButton.icon(
                              onPressed: () {
                                Clipboard.setData(ClipboardData(text: lastError!));
                                toast(context, 'اتنسخ');
                              },
                              icon: const Icon(Icons.copy, size: 16),
                              label: const Text('نسخ'),
                            ),
                            const Spacer(),
                            IconButton(
                              tooltip: 'إغلاق',
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () => setState(() {
                                lastError = null;
                                errorConvo = null;
                              }),
                            ),
                          ]),
                        ]),
                      ),
                    ),
                ]),
        ),
        if (mode != Mode.chat)
          InputChip(avatar: Icon(mode.icon), label: Text(mode.hint), onDeleted: () => setState(() => mode = Mode.chat)),
        if (image != null)
          InputChip(avatar: CircleAvatar(backgroundImage: MemoryImage(image!)), label: const Text('صورة مرفقة'), onDeleted: () => setState(() => image = null)),
        Padding(
          padding: EdgeInsets.fromLTRB(10, 4, 10, 10 + keyboardGap(context)),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(
              child: Container(
                decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(28)),
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  IconButton(tooltip: 'الأدوات والمرفقات', onPressed: busy ? null : menu, icon: const Icon(Icons.add_circle_outline)),
                  Expanded(
                    child: TextField(
                      controller: input,
                      focusNode: inputFocus,
                      minLines: 1,
                      maxLines: 4,
                      decoration: InputDecoration(border: InputBorder.none, hintText: recording ? 'بسجل...' : mode.hint),
                    ),
                  ),
                  IconButton(
                      tooltip: recording ? 'وقّف التسجيل' : 'إملاء بالصوت',
                      onPressed: busy ? null : dictate,
                      icon: Icon(recording ? Icons.stop_circle : Icons.mic_none, color: recording ? Colors.redAccent : null)),
                ]),
              ),
            ),
            const SizedBox(width: 8),
            // زرار واحد: وقّف وهو بيرد، إرسال لو فيه كلام أو صورة، ومكالمة لو فاضي
            ValueListenableBuilder(
              valueListenable: input,
              builder: (_, value, __) {
                final stopping = stopper != null;
                final writing = value.text.trim().isNotEmpty || image != null;
                final label = stopping ? 'وقّف' : (writing ? 'إرسال' : 'مكالمة صوتية مباشرة');
                return Semantics(
                  button: true,
                  label: label,
                  child: Tooltip(
                    message: label,
                    excludeFromSemantics: true,
                    child: Orb(
                      size: 52,
                      icon: stopping ? Icons.stop : (writing ? Icons.send : Icons.graphic_eq),
                      glow: true,
                      onTap: stopping
                          ? () => stopper?.stop()
                          : writing
                              ? (busy || recording ? null : send)
                              : call,
                    ),
                  ),
                );
              },
            ),
          ]),
        ),
      ]),
    );
  }
}
