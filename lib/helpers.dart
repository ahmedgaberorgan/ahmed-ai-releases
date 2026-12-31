import 'dart:convert';
import 'dart:typed_data';
import 'ideas.dart' show smart;

/// سؤال واحد للذكاء الاصطناعي، ومعاه صورة أو صوت لو فيه
Future<String> askAi(String prompt, {Uint8List? data, String? mime}) => smart([
      {
        'role': 'user',
        'parts': [
          {'text': prompt},
          if (data != null) {'inlineData': {'mimeType': mime ?? 'application/octet-stream', 'data': base64Encode(data)}},
        ]
      }
    ]);

/// يستخرج أول كائن JSON صالح من رد الموديل بأمان حتى لو حاطه جوه ```json أو معاه كلام زيادة
Map<String, dynamic> extractJsonObject(String reply) {
  var text = reply.trim();
  // لو الموديل حط الـ JSON جوه بلوك ماركداون ناخده الأول
  final fenced = RegExp(r'```(?:json)?\s*([\s\S]*?)```', caseSensitive: false).firstMatch(text);
  if (fenced != null) {
    final inner = fenced.group(1)!.trim();
    if (inner.startsWith('{')) text = inner;
  }

  // مسح متوازن للأقواس مع احترام النصوص والهروب عشان لو فيه { } في كلام بعده ما يبوظش
  var start = text.indexOf('{');
  while (start >= 0) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < text.length; i++) {
      final ch = text.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C) {
          escaped = true;
        } else if (ch == 0x22) {
          inString = false;
        }
        continue;
      }
      if (ch == 0x22) {
        inString = true;
      } else if (ch == 0x7B) {
        depth++;
      } else if (ch == 0x7D) {
        depth--;
        if (depth == 0) {
          final candidate = text.substring(start, i + 1);
          try {
            final decoded = jsonDecode(candidate);
            if (decoded is Map<String, dynamic>) return decoded;
            if (decoded is Map) return Map<String, dynamic>.from(decoded);
          } on FormatException {
            // جرّب الكائن اللي بعده لو فيه
          }
          break;
        }
      }
    }
    start = text.indexOf('{', start + 1);
  }
  throw 'مفهمتش الرد، جرّب تاني';
}

Future<Map<String, dynamic>> askJson(String prompt, {Uint8List? data, String? mime}) async {
  final reply = await askAi('$prompt\nرد بـ JSON صالح بس من غير أي كلام تاني أو شرح.', data: data, mime: mime);
  return extractJsonObject(reply);
}
