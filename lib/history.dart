import 'dart:convert';
import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:path_provider/path_provider.dart';
import 'ai.dart';

class Convo {
  Convo(this.id, this.messages, this.updated);
  Convo.empty() : this('${DateTime.now().microsecondsSinceEpoch}', [], DateTime.now());
  final String id;
  final List<Msg> messages;
  DateTime updated;

  String get title {
    for (final m in messages) {
      if (m.user && m.text.isNotEmpty) return m.text.replaceAll('\n', ' ');
    }
    return 'محادثة';
  }
}

/// كل محادثة ملف لوحده
Future<Directory> _dir() async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) throw 'سجل دخول الأول';
  final root = (await getApplicationDocumentsDirectory()).path;
  final old = Directory('$root/chats');
  final d = Directory('$root/chats_$uid');
  // المحادثات القديمة بتتنقل لأول حساب يفتح
  if (await old.exists() && !await d.exists()) await old.rename(d.path);
  return d.create(recursive: true);
}

String _safeId(String raw) {
  final clean = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
  return clean.isEmpty ? '${DateTime.now().microsecondsSinceEpoch}' : clean;
}

Future<List<Convo>> loadConvos() async {
  if (FirebaseAuth.instance.currentUser == null) return [];
  final out = <Convo>[];
  await for (final f in (await _dir()).list()) {
    if (f is! File || !f.path.endsWith('.json')) continue;
    try {
      final j = jsonDecode(await f.readAsString());
      out.add(Convo(_safeId('${j['id']}'), [for (final m in j['messages']) Msg.fromJson(m)], DateTime.parse(j['updated'])));
    } catch (_) {} // ملف بايظ: نتخطاه
  }
  return out..sort((a, b) => b.updated.compareTo(a.updated));
}

Future<void> _queue = Future.value();

/// الحفظ بالترتيب عشان كتابتين ما يتخانقوش على نفس الملف
Future<void> saveConvo(Convo c) {
  c.updated = DateTime.now();
  final id = _safeId(c.id);
  final data = jsonEncode({'id': id, 'updated': c.updated.toIso8601String(), 'messages': [for (final m in c.messages) m.toJson()]});
  return _queue = _queue.catchError((_) {}).then((_) async {
    if (FirebaseAuth.instance.currentUser == null) return;
    final path = '${(await _dir()).path}/$id.json';
    await (await File('$path.tmp').writeAsString(data)).rename(path);
  });
}

Future<void> deleteConvo(Convo c) async {
  await _queue.catchError((_) {});
  if (FirebaseAuth.instance.currentUser == null) return;
  final f = File('${(await _dir()).path}/${_safeId(c.id)}.json');
  if (await f.exists()) await f.delete();
}
