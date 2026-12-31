import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'ai.dart';
import 'api.dart';
import 'free.dart';
import 'package:share_plus/share_plus.dart' show SharePlus, ShareParams, XFile;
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
  summary('الصق النص للتلخيص', Icons.short_text, 'لخّص النص ده في نقط واضحة:\n'),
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
  final drawerSearch = TextEditingController();
  final scroll = ScrollController();
  final recorder = AudioRecorder();
  final inputFocus = FocusNode();
  Convo convo = Convo.empty();
  List<Convo> convos = [];
  List<Msg> get chat => convo.messages;
  String model = 'auto';
  Mode mode = Mode.chat;
  Mode _lastAttemptMode = Mode.chat;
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
    }).catchError((_) {});
    storage.read(key: 'selectedModel').then((saved) {
      if (!mounted || saved == null || saved.isEmpty) return;
      if (models.any((m) => m['id'] == saved)) {
        setState(() => model = saved);
      }
    }).catchError((_) {});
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
          duration: const Duration(seconds: 12),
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
              duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
        }
      });

  void send() => run(() async {
        final typed = input.text.trim();
        final attached = image;
        if (typed.isEmpty && attached == null) return;
        final usedMode = mode;
        _lastAttemptMode = usedMode;
        final msg = Msg(true, '${usedMode.prefix}${typed.isEmpty ? 'حلّل الصورة دي' : typed}', image: attached);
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
          await answer(c, web: usedMode == Mode.web, draw: usedMode == Mode.draw, remind: usedMode == Mode.chat);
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

  /// يعيد محاولة آخر رسالة من غير ما يمسحها أو يكررها، بنفس الوضع اللي فشلت فيه
  void retryLast() => run(() async {
        final c = convo;
        if (c.messages.isEmpty || !c.messages.last.user) return;
        final retryMode = _lastAttemptMode;
        setState(() {
          lastError = null;
          errorConvo = null;
        });
        try {
          await answer(c, web: retryMode == Mode.web, draw: retryMode == Mode.draw, remind: retryMode == Mode.chat);
          if (mounted && mode == Mode.draw) setState(() => mode = Mode.chat);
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
    setState(() {
      replying = c;
      // الإيقاف شغال مع كل الموديلات (البث والعادي وتوليد الصور)
      stopper = stop;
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

  /// يعيد آخر رد بنفس وضعه (ويب أو شات عادي)، ولو فشل الرد القديم بيرجع
  void regenerate() => run(() async {
        final c = convo;
        if (c.messages.isEmpty) return;
        final old = c.messages.last.user ? null : c.messages.removeLast();
        final wasWeb = mode == Mode.web || (old?.by?.contains('بحث') ?? false);
        setState(() {});
        try {
          await answer(c, web: wasWeb, remind: !wasWeb && mode == Mode.chat);
        } catch (_) {
          if (old != null) c.messages.add(old);
          rethrow;
        }
      });

  Future<void> shareImageBytes(Uint8List bytes, {String? caption}) async {
    try {
      final mime = detectImageMime(bytes);
      final ext = mime == 'image/png' ? 'png' : (mime == 'image/webp' ? 'webp' : 'jpg');
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/ai_image_${DateTime.now().millisecondsSinceEpoch}.$ext';
      await File(path).writeAsBytes(bytes);
      await SharePlus.instance.share(ShareParams(
        files: [XFile(path)],
        text: (caption != null && caption.trim().isNotEmpty) ? caption.trim() : null,
      ));
    } catch (e) {
      if (mounted) toast(context, 'مقدرتش أشارك الصورة: $e');
    }
  }

  void viewFullImage(Uint8List bytes, {String? caption}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            actions: [
              IconButton(
                tooltip: 'مشاركة أو حفظ الصورة',
                icon: const Icon(Icons.share),
                onPressed: () => shareImageBytes(bytes, caption: caption),
              ),
            ],
          ),
          body: Center(
            child: InteractiveViewer(
              minScale: 0.5,
              maxScale: 4.0,
              child: Image.memory(bytes),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> pick(ImageSource source) => run(() async {
        final file = await ImagePicker().pickImage(source: source, maxWidth: 1280, imageQuality: 82);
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
      await recorder.stop().catchError((_) => null);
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

  void startNewChat() {
    setState(() {
      convo = Convo.empty();
      lastError = null;
      errorConvo = null;
      image = null;
      mode = Mode.chat;
    });
  }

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
                  Orb(size: 46, icon: icon),
                  const SizedBox(height: 6),
                  Text(title, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                ]),
              );
          void set(Mode m) => setState(() => mode = m);
          Widget group(String heading, List<Widget> items) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                    child: Text(heading, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: cyan)),
                  ),
                  GridView.count(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisCount: 3,
                    childAspectRatio: 1.05,
                    children: items,
                  ),
                ],
              );
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.78),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                children: [
                  group('الشات والصور والويب', [
                    item(Icons.photo, 'تحليل صورة', () => pick(ImageSource.gallery)),
                    item(Icons.camera_alt, 'الكاميرا', () => pick(ImageSource.camera)),
                    item(Mode.draw.icon, 'توليد صورة', () => set(Mode.draw)),
                    item(Mode.web.icon, 'بحث في الويب', () => set(Mode.web)),
                    item(Mode.summary.icon, 'تلخيص', () => set(Mode.summary)),
                    item(Mode.translate.icon, 'ترجمة', () => set(Mode.translate)),
                  ]),
                  group('المساعدة الذكية والمكفوفين', [
                    item(Icons.accessibility_new, 'وضع المشي للمكفوفين', () => go(const LivePage(assist: 'walk'))),
                    item(Icons.visibility, 'إيه قدامي واقرالي', () => go(const SeePage())),
                    item(Icons.search, 'فين الحاجة؟', () => go(const LivePage(assist: 'find'))),
                    item(Icons.shield, 'كاشف النصب', () => go(const ScamPage())),
                    item(Icons.reply_all, 'رد بدالي', () => go(const SharePage())),
                    item(Icons.wb_sunny, 'ملخص الصبح', () => go(const BriefPage())),
                  ]),
                  group('المصاريف والمال', [
                    item(Icons.account_balance_wallet, 'مصاريفي', () => go(const ExpensesPage())),
                    item(Icons.receipt_long, 'صوّر فاتورة', () => go(const BillPage())),
                    item(Icons.call_split, 'اقسم الحساب', () => go(const SplitPage())),
                  ]),
                  group('الإبداع والبرمجة والتنظيم', [
                    item(Icons.code, 'البرمجة', () => go(const CoderPage())),
                    item(Icons.movie, 'المونتاج', () => go(const ExtraPage(Part.montage))),
                    item(Icons.video_call, 'فيديو من وصف', () => go(const ExtraPage(Part.video))),
                    item(Icons.alarm, 'تذكير ومكالمة', () => go(const ExtraPage(Part.remind))),
                    item(Icons.school, 'تدريب ومذاكرة', () => go(const ExtraPage(Part.learn))),
                  ]),
                ],
              ),
            ),
          );
        },
      );

  void open(Convo c) {
    Navigator.pop(context); // اقفل القايمة
    setState(() {
      convo = c;
      if (errorConvo != c) {
        lastError = null;
        errorConvo = null;
      }
    });
    toEnd();
  }

  // في العربي الـ drawer بيفتح من اليمين
  Widget drawer() {
    return Drawer(
      backgroundColor: surface,
      child: SafeArea(
        child: StatefulBuilder(
          builder: (_, setDrawer) {
            final q = drawerSearch.text.trim().toLowerCase();
            final filtered = q.isEmpty
                ? convos
                : convos
                    .where((c) => c.title.toLowerCase().contains(q) || c.messages.any((m) => m.text.toLowerCase().contains(q)))
                    .toList();
            return Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  onPressed: () {
                    drawerSearch.clear();
                    open(Convo.empty());
                  },
                  icon: const Icon(Icons.add),
                  label: const Text('محادثة جديدة'),
                ),
              ),
              if (convos.length > 3)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: TextField(
                    controller: drawerSearch,
                    onChanged: (_) => setDrawer(() {}),
                    decoration: InputDecoration(
                      hintText: 'دوّر في محادثاتك...',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: q.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () {
                                drawerSearch.clear();
                                setDrawer(() {});
                              },
                            ),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                    ),
                  ),
                ),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Text(q.isEmpty ? 'لسه مفيش محادثات محفوظة' : 'مفيش نتايج للبحث',
                            style: const TextStyle(color: Colors.white54)))
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final c = filtered[i];
                          return ListTile(
                            selected: c.id == convo.id,
                            selectedTileColor: violet.withValues(alpha: 0.14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text('${c.updated.day}/${c.updated.month}/${c.updated.year} · ${c.messages.length} رسالة',
                                style: const TextStyle(fontSize: 11, color: Colors.white54)),
                            onTap: () => open(c),
                            trailing: IconButton(
                              tooltip: 'امسح المحادثة',
                              icon: const Icon(Icons.delete_outline, size: 20),
                              onPressed: busy ? null : () => confirmDelete(c),
                            ),
                          );
                        },
                      ),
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
            ]);
          },
        ),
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
        onSelected: (v) {
          setState(() => model = v);
          storage.write(key: 'selectedModel', value: v).catchError((_) {});
        },
        itemBuilder: (_) => [
          for (final m in models)
            PopupMenuItem(
              value: m['id'] as String,
              child: Row(children: [
                Icon(m['id'] == model ? Icons.check_circle : Icons.circle_outlined,
                    size: 18, color: m['id'] == model ? cyan : Colors.white38),
                const SizedBox(width: 10),
                Flexible(child: Text(m['label'] as String)),
              ]),
            ),
        ],
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: Text(models.firstWhere((m) => m['id'] == model, orElse: () => models.first)['label'] as String,
                overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          const Icon(Icons.expand_more),
        ]),
      );

  TextDirection _dirOf(String text) => RegExp(r'[\u0600-\u06FF]').hasMatch(text) ? TextDirection.rtl : TextDirection.ltr;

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
            child: GestureDetector(
              onTap: () => viewFullImage(m.image!, caption: m.text),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.memory(
                  m.image!,
                  height: 220,
                  errorBuilder: (_, __, ___) => const ListTile(
                    leading: Icon(Icons.broken_image),
                    title: Text('مقدرتش أعرض الصورة'),
                  ),
                ),
              ),
            ),
          ),
        if (m.text.isNotEmpty)
          m.user
              ? SelectableText(m.text, textDirection: _dirOf(m.text))
              : SelectionArea(child: GptMarkdown(m.text, textDirection: _dirOf(m.text))),
        if (!m.user && !live)
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 2, children: [
            if (m.by != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: Text(m.by!, style: const TextStyle(fontSize: 11, color: Colors.white38)),
              ),
            if (m.text.isNotEmpty)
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
            if (m.image != null)
              IconButton(
                tooltip: 'مشاركة الصورة',
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                icon: const Icon(Icons.ios_share),
                onPressed: () => shareImageBytes(m.image!, caption: m.text),
              )
            else if (m.text.isNotEmpty)
              IconButton(
                tooltip: 'مشاركة',
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                icon: const Icon(Icons.share),
                onPressed: () => SharePlus.instance.share(ShareParams(text: m.text)),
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
    drawerSearch.dispose();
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
          IconButton(tooltip: 'محادثة جديدة', onPressed: startNewChat, icon: const Icon(Icons.add_comment_outlined)),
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
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                          SizedBox(width: 8),
                          Text('بيفكّر...', style: TextStyle(fontSize: 12, color: Colors.white54)),
                        ]),
                      ),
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
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(color: Colors.white10),
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  IconButton(tooltip: 'الأدوات والمرفقات', onPressed: busy ? null : menu, icon: const Icon(Icons.add_circle_outline)),
                  Expanded(
                    child: TextField(
                      controller: input,
                      focusNode: inputFocus,
                      minLines: 1,
                      maxLines: 4,
                      decoration: InputDecoration(
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        hintText: recording ? 'بسجل...' : mode.hint,
                      ),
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
                              : (busy ? null : call),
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
