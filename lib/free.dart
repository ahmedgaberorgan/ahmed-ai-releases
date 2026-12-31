import 'dart:async';
import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'api.dart';
import 'reminder.dart';
import 'features.dart';

/// زرار الإيقاف: بيقفل الاتصال، والكلام اللي وصل بيفضل
class Stopper {
  http.Client? _client;
  bool stopped = false;
  void attach(http.Client client) {
    _client = client;
    if (stopped) client.close();
  }

  void stop() {
    stopped = true;
    _client?.close();
  }
}

class _ToolBuffer {
  String name = '';
  String args = '';
}

/// تجميع ردود البث وأدوات الموديل المجاني (بيدعم أكتر من أداة وتقطيع الـ JSON)
class FreeSseParser {
  String text = '';
  final Map<int, _ToolBuffer> _tools = {};
  int _nextImplicitIdx = 0;

  bool _isCompleteJsonObject(String s) {
    final trimmed = s.trim();
    if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) return false;
    try {
      return jsonDecode(trimmed) is Map;
    } catch (_) {
      return false;
    }
  }

  /// يعالج سطر SSE واحد ويرجع true لو البث انتهى ([DONE]) أو النص الجديد لو وصل كلام
  ({bool done, String? piece}) addLine(String line) {
    if (!line.startsWith('data:')) return (done: false, piece: null);
    final data = line.substring(5).trim();
    if (data.isEmpty) return (done: false, piece: null);
    if (data == '[DONE]') return (done: true, piece: null);
    final dynamic decoded;
    try {
      decoded = jsonDecode(data);
    } on FormatException {
      // سطر مقطوع أو تالف من البث: نتجاهله بدل ما نوقع الرد كله
      return (done: false, piece: null);
    }
    if (decoded is! Map<String, dynamic>) return (done: false, piece: null);
    if (decoded['error'] != null) {
      final err = decoded['error'];
      final msg = err is Map ? (err['message'] ?? '$err') : '$err';
      throw 'الموديل المجاني: $msg';
    }
    final choices = decoded['choices'];
    final has = choices is List && choices.isNotEmpty && choices.first is Map;
    final dynamic delta = has ? choices.first['delta'] : null;
    final dynamic message = has ? choices.first['message'] : null;
    final piece = has
        ? (delta is Map ? delta['content'] : (message is Map ? message['content'] : null))
        : decoded['response'];
    final calls = has
        ? (delta is Map ? delta['tool_calls'] : (message is Map ? message['tool_calls'] : null))
        : decoded['tool_calls'];
    if (calls is List) {
      for (var i = 0; i < calls.length; i++) {
        final raw = calls[i];
        if (raw is! Map) continue;
        final int idx;
        if (raw['index'] is num) {
          idx = (raw['index'] as num).toInt();
        } else {
          final existing = _tools[i];
          if (existing != null && existing.name.isNotEmpty && _isCompleteJsonObject(existing.args)) {
            while (_tools.containsKey(_nextImplicitIdx)) {
              _nextImplicitIdx++;
            }
            idx = _nextImplicitIdx++;
          } else {
            idx = i;
          }
        }
        final buf = _tools.putIfAbsent(idx, _ToolBuffer.new);
        final f = raw['function'] is Map ? raw['function'] as Map : raw;
        final n = f['name'];
        if (n is String && n.isNotEmpty) {
          // بعض السيرفرات بتبعت الاسم كامل مع كل قطعة بدل التقطيع
          if (buf.name != n) buf.name = buf.name.isEmpty ? n : (n.startsWith(buf.name) ? n : buf.name + n);
        }
        final a = f['arguments'];
        if (a is String) {
          if (a.isNotEmpty) buf.args += a;
        } else if (a is Map || a is List) {
          buf.args = jsonEncode(a);
        }
      }
    }
    if (piece is String && piece.isNotEmpty) {
      text += piece;
      return (done: false, piece: piece);
    }
    return (done: false, piece: null);
  }

  List<({String name, Map args})> get toolCalls {
    final out = <({String name, Map args})>[];
    final keys = _tools.keys.toList()..sort();
    for (final k in keys) {
      final buf = _tools[k]!;
      if (buf.name.isEmpty) continue;
      Map parsed = {};
      if (buf.args.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(buf.args);
          if (decoded is Map) parsed = decoded;
        } catch (_) {}
      }
      out.add((name: buf.name, args: parsed));
    }
    return out;
  }
}

/// الموديل المجاني على السيرفر، والرد بييجي حتة حتة
Future<String> freeChat(List<Map<String, String>> messages,
    {String? image, void Function(String)? onText, Stopper? stop, bool remind = false, Duration? firstWait}) async {
  if (serverUrl.isEmpty) throw 'الموديل المجاني مش متفعّل في النسخة دي';
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) throw 'سجل دخول الأول';
  if (stop?.stopped ?? false) return '';
  final client = http.Client();
  stop?.attach(client);
  final parser = FreeSseParser();
  var late = false;
  // مهلة أول رد فعلي (مش بس اتصال الهيدر): لو السيرفر سكت بعد 200 نقطع ونبدّل بسرعة
  final deadline = firstWait == null
      ? null
      : Timer(firstWait, () {
          late = true;
          client.close();
        });
  try {
    final token = await user.getIdToken().timeout(const Duration(seconds: 15));
    if (stop?.stopped ?? false) return parser.text;
    final req = http.Request('POST', Uri.parse(serverUrl))
      ..headers['Authorization'] = 'Bearer $token'
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({
        'free': true,
        'messages': messages,
        if (image != null) 'image': image,
        if (remind) 'remind': true,
        if (remind) 'now': '${DateTime.now()}',
      });
    final res = await client.send(req).timeout(firstWait ?? const Duration(seconds: 15));
    if (res.statusCode != 200) {
      deadline?.cancel();
      final body = await res.stream.bytesToString().timeout(const Duration(seconds: 10));
      String? why;
      try {
        why = jsonDecode(body)['error']['message'] as String?;
      } catch (_) {}
      if (res.statusCode == 503 || res.statusCode == 502 || res.statusCode == 504) {
        throw why ?? 'الموديل المجاني عليه ضغط دلوقتي (${res.statusCode})، جرّب تاني بعد شوية';
      }
      throw why ?? 'خطأ ${res.statusCode}';
    }
    await for (final line in res.stream
        .timeout(const Duration(seconds: 25))
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())) {
      if (line.startsWith('data:')) deadline?.cancel();
      final step = parser.addLine(line);
      if (step.piece != null) onText?.call(parser.text);
      if (step.done) break;
    }
  } catch (_) {
    if (!(stop?.stopped ?? false)) {
      if (late && parser.text.isEmpty) throw TimeoutException('الموديل المجاني اتأخر');
      if (parser.text.isEmpty) rethrow;
      parser.text += '\n\n(الرد اتقطع)'; // اللي وصل ما يضيعش
    }
  } finally {
    deadline?.cancel();
    client.close();
  }
  var text = parser.text;
  if (remind && !(stop?.stopped ?? false)) {
    for (final call in parser.toolCalls) {
      String? done;
      if (call.name == 'set_reminder') {
        done = await runReminder(call.args);
      } else if (call.name == 'open_feature') {
        done = openFeature(call.args);
      }
      if (done != null && done.isNotEmpty) {
        text = text.isEmpty ? done : '$text\n$done';
      }
    }
  }
  if (text.isEmpty && !(stop?.stopped ?? false)) throw 'مفيش رد، جرّب صيغة تانية';
  return text;
}
