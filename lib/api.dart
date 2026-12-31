import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

// الشات المجاني بيعدي على السيرفر من غير مفتاح، ومفاتيح المستخدم متخزنة مشفرة على موبايله
const storage = FlutterSecureStorage();
const wait = Duration(seconds: 90);
const long = Duration(minutes: 10);
const geminiBase = 'https://generativelanguage.googleapis.com/v1beta';

const serverUrl = String.fromEnvironment('SERVER_URL');

final hasKey = ValueNotifier<bool>(false);

/// بتتحط من main: تفتح شاشة إضافة مفتاح Gemini وقت ما ميزة تحتاجه
Future<void> Function()? askForKey;
Future<void>? _asking;
/// باقي الخدمات: تفتح صفحة ربط المفتاح وقت الحاجة
Future<void> Function(String name)? askForService;

Future<void> restoreKey() async {
  try {
    hasKey.value = (await storage.read(key: 'Gemini'))?.isNotEmpty ?? false;
  } on PlatformException {
    // التخزين المشفر بيبوظ أحياناً بعد استرجاع نسخة احتياطية: نمسحه والمستخدم يدخل المفتاح تاني
    await storage.deleteAll();
    hasKey.value = false;
  }
}

Future<String> keyOf(String name) async {
  var k = await storage.read(key: name);
  if (name == 'Gemini' && (k == null || k.isEmpty) && askForKey != null) {
    await (_asking ??= askForKey!().whenComplete(() => _asking = null));
    k = await storage.read(key: name);
  }
  if ((k == null || k.isEmpty) && name != 'Gemini' && askForService != null) {
    await askForService!(name);
    k = await storage.read(key: name);
  }
  if (k == null || k.isEmpty) throw 'الميزة دي محتاجة مفتاح $name (من الإعدادات في القايمة)';
  return k;
}

/// يتأكد إن المفتاح شغال قبل ما يحفظه
Future<void> saveGeminiKey(String key) async {
  final clean = key.trim();
  if (clean.isEmpty) throw 'المفتاح فاضي';
  final res = await http.get(Uri.parse('$geminiBase/models'), headers: {'x-goog-api-key': clean}).timeout(wait);
  decode(res);
  await storage.write(key: 'Gemini', value: clean);
  hasKey.value = true;
}

Future<void> forgetGeminiKey() async {
  await storage.delete(key: 'Gemini');
  hasKey.value = false;
}

/// أخطاء الشبكة برسالة مفهومة، والتفاصيل تحتها عشان تعرف السبب
String friendly(Object e) {
  if (e is TimeoutException) return 'الموديل اتأخر في الرد، جرّب تاني أو اختار موديل تاني';
  final s = '$e';
  if (e is http.ClientException || s.contains('SocketException') || s.contains('HandshakeException')) {
    return 'مقدرتش أوصل للخدمة، اتأكد من الإنترنت\n$s';
  }
  if (RegExp(r'503|high demand|UNAVAILABLE|overloaded', caseSensitive: false).hasMatch(s)) {
    return 'الموديل عليه ضغط دلوقتي (503)، جرّب تاني بعد شوية أو استخدم Gemma 4';
  }
  if (RegExp(r'502|504|bad gateway|gateway timeout', caseSensitive: false).hasMatch(s)) {
    return 'السيرفر اتأخر أو مش متاح مؤقتاً، جرّب تاني بعد شوية';
  }
  return s;
}

dynamic decode(http.Response res) {
  if (res.statusCode >= 200 && res.statusCode < 300) return jsonDecode(utf8.decode(res.bodyBytes));
  if (res.statusCode == 429) throw 'خلصت الحصة المجانية دلوقتي، استنى شوية أو جرّب موديل تاني';
  if (res.statusCode == 503) throw 'الموديل عليه ضغط دلوقتي (503)، جرّب تاني بعد شوية أو استخدم Gemma 4';
  if (res.statusCode == 502 || res.statusCode == 504) {
    throw 'السيرفر اتأخر أو مش متاح مؤقتاً (${res.statusCode})، جرّب تاني بعد شوية';
  }
  if (res.statusCode == 500) throw 'حصل خطأ مؤقت في السيرفر (500)، جرّب تاني بعد شوية';
  String? why;
  try {
    final e = jsonDecode(utf8.decode(res.bodyBytes));
    why = (e['error']?['message'] ?? e['detail']?['message'] ?? e['detail'])?.toString();
  } catch (_) {}
  throw 'خطأ ${res.statusCode}${why == null ? '' : ': $why'}';
}
