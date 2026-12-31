import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:path_provider/path_provider.dart';

const maxFile = 200 * 1024; // للملف الواحد
const maxProject = 400 * 1024; // لكل المشروع، لأنه بيتبعت للموديل مع كل طلب
const maxFiles = 100;
const maxZip = 8 * 1024 * 1024;

/// فولدرات ملهاش لازمة في أي مشروع
const _skip = {'.git', 'node_modules', 'build', '.dart_tool', '.idea', '.gradle', 'dist', '__MACOSX', 'Pods'};

class Turn {
  Turn(this.user, this.text);
  final bool user;
  final String text;
}

class Project {
  Project(this.id, this.name, this.files, this.turns, this.updated);
  Project.empty() : this('${DateTime.now().microsecondsSinceEpoch}', 'مشروع جديد', {}, [], DateTime.now());
  final String id;
  String name;
  final Map<String, String> files; // المسار -> المحتوى
  final List<Turn> turns;
  DateTime updated;

  bool get isEmpty => files.isEmpty && turns.isEmpty;
  int get size => files.values.fold(0, (sum, v) => sum + utf8.encode(v).length);

  /// يضيف أو يعدّل ملف. بيرجع سبب الرفض، أو null لو تمام
  String? put(String raw, String content) {
    final path = cleanPath(raw);
    final length = utf8.encode(content).length;
    if (length > maxFile) return '$path أكبر من 200 كيلو';
    if (!files.containsKey(path) && files.length >= maxFiles) return 'المشروع وصل لأقصى عدد ملفات';
    final old = files[path] == null ? 0 : utf8.encode(files[path]!).length;
    if (size - old + length > maxProject) return 'المشروع أكبر من 400 كيلو';
    files[path] = content;
    return null;
  }
}

/// الأسامي جاية من برا أو من الموديل: من غير مسارات بتطلع بره المشروع
String cleanPath(String raw) {
  final parts = raw.replaceAll('\\', '/').split('/').where((p) => p.isNotEmpty && p != '.' && p != '..');
  return parts.isEmpty ? 'file.txt' : parts.join('/');
}

/// null لو الملف مش نصي
String? asText(List<int> bytes) {
  try {
    final text = utf8.decode(bytes);
    return text.contains('\u0000') ? null : text;
  } on FormatException {
    return null;
  }
}

const maxEntries = 1000;
const maxTotalUnzipped = 10 * 1024 * 1024;

String _safeId(String raw) {
  final clean = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
  return clean.isEmpty ? '${DateTime.now().microsecondsSinceEpoch}' : clean;
}

/// يفك الـ zip جوه المشروع، ويرجع عدد الملفات اللي دخلت واللي اتسابت
({int added, int skipped}) importZip(Project project, Uint8List bytes) {
  if (bytes.length > maxZip) throw 'ملف الـ zip أكبر من 8 ميجا';
  var added = 0, skipped = 0, seen = 0, total = 0;
  for (final f in ZipDecoder().decodeBytes(bytes)) {
    if (!f.isFile) continue;
    if (++seen > maxEntries) throw 'ملف الـ zip فيه ملفات كتير أوي';
    final path = cleanPath(f.name);
    if (path.split('/').any(_skip.contains)) continue;
    // الحجم بيتفحص قبل الفك وبعده عشان ملف ضخم أو هيدر متزور ما يوقعش التطبيق
    if (f.size > maxFile || total + f.size > maxTotalUnzipped) {
      skipped++;
      continue;
    }
    final raw = f.content as List<int>;
    total += raw.length;
    if (raw.length > maxFile || total > maxTotalUnzipped) {
      skipped++;
      continue;
    }
    final text = asText(raw);
    if (text == null || project.put(path, text) != null) {
      skipped++;
    } else {
      added++;
    }
  }
  return (added: added, skipped: skipped);
}

Future<String> exportZip(Project project) async {
  final archive = Archive();
  for (final f in project.files.entries) {
    final data = utf8.encode(f.value);
    archive.addFile(ArchiveFile(f.key, data.length, data));
  }
  final List<int>? bytes = ZipEncoder().encode(archive);
  final safe = project.name.replaceAll(RegExp(r'[^\w\u0600-\u06FF\- ]'), '').trim();
  final path = '${(await getTemporaryDirectory()).path}/${safe.isEmpty ? 'project' : safe}.zip';
  await File(path).writeAsBytes(bytes!);
  return path;
}

// ---------- الحفظ: ملف لكل مشروع، وفولدر لكل مستخدم ----------
Future<Directory> _dir() async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) throw 'سجل دخول الأول';
  final root = (await getApplicationDocumentsDirectory()).path;
  return Directory('$root/projects_$uid').create(recursive: true);
}

Future<void> _queue = Future.value();

Future<void> saveProject(Project p) {
  p.updated = DateTime.now();
  final id = _safeId(p.id);
  final data = jsonEncode({
    'id': id,
    'name': p.name,
    'updated': p.updated.toIso8601String(),
    'files': p.files,
    'turns': [for (final t in p.turns) {'user': t.user, 'text': t.text}],
  });
  return _queue = _queue.catchError((_) {}).then((_) async {
    final path = '${(await _dir()).path}/$id.json';
    await (await File('$path.tmp').writeAsString(data)).rename(path);
  });
}

Future<List<Project>> loadProjects() async {
  await _queue.catchError((_) {});
  final out = <Project>[];
  await for (final f in (await _dir()).list()) {
    if (f is! File || !f.path.endsWith('.json')) continue;
    try {
      final j = jsonDecode(await f.readAsString());
      out.add(Project(_safeId('${j['id']}'), j['name'], Map<String, String>.from(j['files']),
          [for (final t in j['turns']) Turn(t['user'], t['text'])], DateTime.parse(j['updated'])));
    } catch (_) {} // ملف بايظ: نتخطاه
  }
  return out..sort((a, b) => b.updated.compareTo(a.updated));
}

Future<void> deleteProject(Project p) async {
  await _queue.catchError((_) {});
  final f = File('${(await _dir()).path}/${_safeId(p.id)}.json');
  if (await f.exists()) await f.delete();
}

/// يدمج ملفات CSS و JS بتاعة المشروع جوه صفحة الـ HTML عشان المعاينة تشتغل
String bundleHtml(String html, Map<String, String> files, [String path = '']) {
  final folder = path.contains('/') ? path.substring(0, path.lastIndexOf('/') + 1) : '';
  String? find(String ref) {
    if (ref.contains('://') || ref.startsWith('//')) return null;
    final clean = cleanPath(ref.split('?').first);
    return files['$folder$clean'] ?? files[clean];
  }

  return html
      .replaceAllMapped(RegExp(r'''<link\b[^>]*?href=["']([^"']+\.css[^"']*)["'][^>]*>''', caseSensitive: false), (m) {
    final css = find(m[1]!);
    return css == null ? m[0]! : '<style>\n${css.replaceAll(RegExp(r'</style', caseSensitive: false), r'<\/style')}\n</style>';
  }).replaceAllMapped(
          RegExp(r'''<script\b([^>]*?)\ssrc=["']([^"']+)["']([^>]*)>\s*</script>''', caseSensitive: false), (m) {
    final js = find(m[2]!);
    return js == null ? m[0]! : '<script${m[1]}${m[3]}>\n${js.replaceAll(RegExp(r'</script', caseSensitive: false), r'<\/script')}\n</script>';
  });
}
