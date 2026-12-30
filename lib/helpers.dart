import 'dart:convert';
import 'dart:typed_data';
import 'ideas.dart' show smart;

/// سؤال واحد للذكاء الاصطناعي، ومعاه صورة أو صوت لو فيه
Future<String> askAi(String prompt, {Uint8List? data, String? mime}) => smart([
      {
        'role': 'user',
        'parts': [
          {'text': prompt},
          if (data != null) {'inlineData': {'mimeType': mime, 'data': base64Encode(data)}},
        ]
      }
    ]);

Future<Map<String, dynamic>> askJson(String prompt, {Uint8List? data, String? mime}) async {
  final reply = await askAi('$prompt\nرد بـ JSON بس من غير أي كلام تاني.', data: data, mime: mime);
  final start = reply.indexOf('{'), end = reply.lastIndexOf('}');
  if (start < 0 || end <= start) throw 'مفهمتش الرد، جرّب تاني';
  try {
    return jsonDecode(reply.substring(start, end + 1)) as Map<String, dynamic>;
  } on FormatException {
    throw 'مفهمتش الرد، جرّب تاني';
  }
}
