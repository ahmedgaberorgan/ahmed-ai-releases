import 'extra.dart' show schedule;

/// أداة التذكير، واحدة للشات والمكالمة
const reminderTool = {
  'name': 'set_reminder',
  'description': 'يظبط تذكير أو اتصال. للوقت النسبي (بعد دقيقة، بعد ساعتين) استخدم in_seconds، '
      'ولساعة محددة استخدم hour و minute بنظام 24 ساعة',
  'parameters': {
    'type': 'OBJECT',
    'properties': {
      'in_seconds': {'type': 'INTEGER', 'description': 'بعد كام ثانية من دلوقتي'},
      'hour': {'type': 'INTEGER'},
      'minute': {'type': 'INTEGER'},
      'text': {'type': 'STRING'},
      'call': {'type': 'BOOLEAN', 'description': 'true لو عايز التطبيق يتصل بيه'},
      'puzzle': {
        'type': 'BOOLEAN',
        'description': 'true بس لو المستخدم طلب بنفسه مسألة حسابية عشان يصحى. غير كده ما تبعتهاش'
      }
    }
  }
};

num? _asNum(dynamic v) => v is num ? v : (v is String ? num.tryParse(v.trim()) : null);
bool _asBool(dynamic v) => v == true || (v is String && v.trim().toLowerCase() == 'true');

/// يحلّل معاملات التذكير من الذكاء الاصطناعي بأمان (حتى لو الأرقام وصلت كنصوص)
({DateTime at, String text, bool call, bool puzzle, bool relative})? parseReminderArgs(
  Map args, {
  DateTime? now,
}) {
  final base = now ?? DateTime.now();
  final after = _asNum(args['in_seconds']);
  final hour = _asNum(args['hour']);
  final DateTime at;
  final bool relative;
  if (after != null && after.isFinite && after > 0) {
    // أقل من 5 ثواني ممكن تعدي قبل ما الأندرويد يسجلها، والحد الأقصى سنة
    final secs = after.clamp(5, 365 * 86400).round();
    at = base.add(Duration(seconds: secs));
    relative = true;
  } else if (hour != null && hour.isFinite && hour >= 0 && hour < 24) {
    final rawMinute = _asNum(args['minute']);
    final minute = rawMinute != null && rawMinute.isFinite ? rawMinute.clamp(0, 59).round() : 0;
    var t = DateTime(base.year, base.month, base.day, hour.toInt(), minute);
    if (!t.isAfter(base)) t = DateTime(t.year, t.month, t.day + 1, t.hour, t.minute);
    at = t;
    relative = false;
  } else {
    return null;
  }
  final puzzle = _asBool(args['puzzle']);
  final call = puzzle || _asBool(args['call']);
  final rawText = '${args['text'] ?? 'تذكير'}'.trim();
  final safeText = rawText.isEmpty ? 'تذكير' : (rawText.length > 200 ? rawText.substring(0, 200) : rawText);
  return (at: at, text: safeText, call: call, puzzle: puzzle, relative: relative);
}

/// بيظبط التذكير ويرجع جملة تأكيد. مش بيرمي خطأ، عشان الطلب ما يتعادش ويتظبط مرتين
Future<String> runReminder(Map args) async {
  try {
    final parsed = parseReminderArgs(args);
    if (parsed == null) return 'معرفتش الميعاد، قولي بعد قد إيه أو الساعة كام';
    await schedule(parsed.at, parsed.text, parsed.call, puzzle: parsed.puzzle);
    String two(int n) => '$n'.padLeft(2, '0');
    final time = parsed.relative
        ? '${two(parsed.at.hour)}:${two(parsed.at.minute)}:${two(parsed.at.second)}'
        : '${two(parsed.at.hour)}:${two(parsed.at.minute)}';
    final kind = parsed.puzzle ? 'مكالمة بمسألة' : (parsed.call ? 'مكالمة' : 'تذكير');
    return 'تمام، ظبطت $kind يوم ${parsed.at.day}/${parsed.at.month} الساعة $time';
  } catch (e) {
    return 'معرفتش أظبط التذكير: $e';
  }
}
