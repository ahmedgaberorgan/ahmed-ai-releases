import 'dart:convert';
import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:path_provider/path_provider.dart';

/// ملف JSON لكل حاجة، ولكل مستخدم فولدر لوحده
Future<File> _file(String name) async {
  if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(name)) throw ArgumentError('Invalid store name: $name');
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) throw 'سجل دخول الأول';
  final root = (await getApplicationDocumentsDirectory()).path;
  final dir = Directory('$root/data_$uid');
  await dir.create(recursive: true);
  return File('${dir.path}/$name.json');
}

Future<List<Map<String, dynamic>>> readList(String name) async {
  final f = await _file(name);
  if (!await f.exists()) return [];
  try {
    return [for (final e in jsonDecode(await f.readAsString()) as List) Map<String, dynamic>.from(e)];
  } catch (_) {
    await f.rename('${f.path}.bad'); // ملف بايظ: نحتفظ بيه بدل ما نكتب فوقه
    return [];
  }
}

Future<void> _queue = Future.value();

/// قراءة وتعديل وكتابة بالترتيب، عشان إضافتين ورا بعض ما يضيعوش بعض
Future<void> updateList(String name, void Function(List<Map<String, dynamic>>) change) {
  return _queue = _queue.catchError((_) {}).then((_) async {
    final list = await readList(name);
    change(list);
    final f = await _file(name);
    await (await File('${f.path}.tmp').writeAsString(jsonEncode(list))).rename(f.path);
  });
}
