import 'dart:convert';
import 'package:ai_app/ai.dart';
import 'package:ai_app/free.dart';
import 'package:ai_app/reminder.dart';
import 'package:ai_app/share.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _FakeClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    throw UnimplementedError();
  }

  @override
  void close() {
    closed = true;
  }
}

void main() {
  group('FreeSseParser', () {
    test('يجمع النص من delta.content ويتجاهل السطور الفاضية وغير الكائنات', () {
      final p = FreeSseParser();
      expect(p.addLine(': heartbeat').done, isFalse);
      expect(p.addLine('data:   ').done, isFalse);
      expect(p.addLine('data: "ignored"').done, isFalse);
      expect(
        p.addLine('data: ${jsonEncode({'choices': [{'delta': {'content': 'أهلاً '}}]})}')
            .piece,
        'أهلاً ',
      );
      expect(
        p.addLine('data: ${jsonEncode({'choices': [{'delta': {'content': 'بيك'}}]})}')
            .piece,
        'بيك',
      );
      expect(p.addLine('data: [DONE]').done, isTrue);
      expect(p.text, 'أهلاً بيك');
    });

    test('يدعم response القديم في Workers AI', () {
      final p = FreeSseParser();
      p.addLine('data: ${jsonEncode({'response': 'تمام'})}');
      expect(p.text, 'تمام');
    });

    test('يرمي رسالة خطأ مفهومة لو الرد فيه error object', () {
      final p = FreeSseParser();
      expect(
        () => p.addLine('data: ${jsonEncode({'error': {'message': 'تعذر التشغيل'}})}'),
        throwsA('الموديل المجاني: تعذر التشغيل'),
      );
    });

    test('يدعم تقطيع اسم/معاملات الأداة ولا يضاعف الاسم المكرر ويدعم أكتر من أداة', () {
      final p = FreeSseParser();
      p.addLine('data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'function': {'name': 'set_reminder', 'arguments': '{"in_sec'}}]}}]})}') ;
      p.addLine('data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'function': {'name': 'set_reminder', 'arguments': 'onds": 60, "text": "دواء"}'}}]}}]})}') ;
      p.addLine('data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 1, 'function': {'name': 'open_feature', 'arguments': {'name': 'find'}}}]}}]})}') ;

      final calls = p.toolCalls;
      expect(calls.length, 2);
      expect(calls[0].name, 'set_reminder');
      expect(calls[0].args, {'in_seconds': 60, 'text': 'دواء'});
      expect(calls[1].name, 'open_feature');
      expect(calls[1].args, {'name': 'find'});
    });
  });

  group('Stopper', () {
    test('يقفل العميل فوراً لو stop اتنادت قبل attach', () {
      final stopper = Stopper();
      final client = _FakeClient();
      stopper.stop();
      stopper.attach(client);
      expect(client.closed, isTrue);
    });
  });

  group('parseReminderArgs', () {
    final now = DateTime(2026, 12, 25, 10, 0, 0);

    test('يقبل الأرقام والمنطقيات كنصوص ويثبت الحدود بأمان', () {
      final parsed = parseReminderArgs(
        {'in_seconds': '120', 'text': '  الميعاد  ', 'puzzle': 'true'},
        now: now,
      );
      expect(parsed, isNotNull);
      expect(parsed!.at, now.add(const Duration(seconds: 120)));
      expect(parsed.text, 'الميعاد');
      expect(parsed.puzzle, isTrue);
      expect(parsed.call, isTrue);
      expect(parsed.relative, isTrue);
    });

    test('يمنع overflow لو in_seconds ضخم ويرفع أقل مدة إلى 5 ثواني', () {
      final tiny = parseReminderArgs({'in_seconds': 1}, now: now);
      expect(tiny!.at, now.add(const Duration(seconds: 5)));

      final huge = parseReminderArgs({'in_seconds': 1e20}, now: now);
      expect(huge!.at, now.add(const Duration(seconds: 365 * 86400)));
    });

    test('يظبط الساعة المحددة لليوم القادم لو الوقت عدى', () {
      final past = parseReminderArgs({'hour': '9', 'minute': '15'}, now: now);
      expect(past!.at, DateTime(2026, 12, 26, 9, 15));
      expect(past.relative, isFalse);

      final future = parseReminderArgs({'hour': 14, 'minute': 30}, now: now);
      expect(future!.at, DateTime(2026, 12, 25, 14, 30));
    });

    test('يرجع null لو مفيش وقت صالح ويقص النص الطويل', () {
      expect(parseReminderArgs({'text': 'نسيت الوقت'}, now: now), isNull);
      final long = parseReminderArgs({'in_seconds': 30, 'text': 'ا' * 300}, now: now);
      expect(long!.text.length, 200);
    });
  });

  group('Msg.fromJson', () {
    test('يتعامل مع الحقول الناقصة من غير كراش', () {
      final m = Msg.fromJson({'user': null, 'text': null, 'image': 123, 'by': null});
      expect(m.user, isFalse);
      expect(m.text, '');
      expect(m.image, isNull);
      expect(m.by, isNull);
    });
  });

  group('normalizeSharedMime', () {
    test('يوحّد MIME بحروف صغيرة ويدعم ogg/opus', () {
      expect(normalizeSharedMime(' Audio/OGG; codecs=opus '), 'audio/ogg');
      expect(normalizeSharedMime('application/ogg'), 'audio/ogg');
      expect(normalizeSharedMime('IMAGE/JPEG; charset=utf-8'), 'image/jpeg');
      expect(normalizeSharedMime('application/pdf'), 'application/pdf');
    });
  });
}
