import 'dart:convert';
import 'dart:typed_data';
import 'package:ai_app/ai.dart';
import 'package:ai_app/dub_plan.dart';
import 'package:ai_app/expenses.dart';
import 'package:ai_app/features.dart';
import 'package:ai_app/free.dart';
import 'package:ai_app/helpers.dart';
import 'package:ai_app/scam.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('planModelOrder (ترتيب الموديلات)', () {
    test('في وضع auto ومع مفتاح Gemini يبدأ بـ Gemini 4 Hydrogen قبل الموديل المجاني', () {
      final order = planModelOrder(
        selectedModel: 'auto',
        hasGeminiKey: true,
        hasSubscription: false,
        hasServer: true,
        hasGroq: true,
        hasRouter: true,
        hasImage: false,
      );
      expect(order.first, 'gemini-4-hydrogen');
      expect(order.indexOf('gemini-3.8-flash'), lessThan(order.indexOf('free')));
      expect(order.last, 'free');
    });

    test('في وضع auto للمشترك يبدأ بـ Gemini قبل Gemma 4 المجاني', () {
      final order = planModelOrder(
        selectedModel: 'auto',
        hasGeminiKey: false,
        hasSubscription: true,
        hasServer: true,
        hasGroq: false,
        hasRouter: false,
        hasImage: false,
      );
      expect(order.first, 'gemini-4-hydrogen');
      expect(order.contains('gemini-3.8-flash'), isTrue);
      expect(order.last, 'free');
    });

    test('في وضع auto بدون مفتاح Gemini ولا اشتراك يبدأ بالمجاني ويسقط على Groq/OpenRouter', () {
      final order = planModelOrder(
        selectedModel: 'auto',
        hasGeminiKey: false,
        hasSubscription: false,
        hasServer: true,
        hasGroq: true,
        hasRouter: true,
        hasImage: false,
      );
      expect(order, ['free', 'groq', 'router']);
    });

    test('مع وجود صورة يتجنب الموديلات النصية فقط (Groq و OpenRouter)', () {
      final order = planModelOrder(
        selectedModel: 'auto',
        hasGeminiKey: true,
        hasSubscription: false,
        hasServer: true,
        hasGroq: true,
        hasRouter: true,
        hasImage: true,
      );
      expect(order.contains('groq'), isFalse);
      expect(order.contains('router'), isFalse);
      expect(order.first, 'gemini-4-hydrogen');
    });

    test('لو اختار المستخدم موديل بعينه يبدأ بيه دايماً', () {
      final order = planModelOrder(
        selectedModel: 'gemini-helium',
        hasGeminiKey: true,
        hasSubscription: false,
        hasServer: true,
        hasGroq: false,
        hasRouter: false,
        hasImage: false,
      );
      expect(order.first, 'gemini-helium');
    });
  });

  group('detectImageMime و normalizeGeminiContents', () {
    test('يكتشف PNG و WebP و GIF و JPEG من البايتات', () {
      expect(detectImageMime(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])), 'image/png');
      expect(detectImageMime(Uint8List.fromList([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])), 'image/webp');
      expect(detectImageMime(Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])), 'image/gif');
      expect(detectImageMime(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])), 'image/jpeg');
    });

    test('يحذف رسائل المساعد في البداية ويدمج الأدوار المتتالية ويحفظ نوع الصورة', () {
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final contents = normalizeGeminiContents([
        Msg(false, 'رد قديم في الأول'),
        Msg(true, 'أول سؤال'),
        Msg(true, 'إضافة على السؤال'),
        Msg(false, 'رد المساعد'),
        Msg(true, 'بص على الصورة', image: png),
      ]);
      expect(contents.length, 3);
      expect(contents[0]['role'], 'user');
      expect((contents[0]['parts'] as List).length, 2);
      expect(contents[1]['role'], 'model');
      expect(contents[2]['role'], 'user');
      final imgPart = (contents[2]['parts'] as List).last as Map;
      expect(imgPart['inlineData']['mimeType'], 'image/png');
    });

    test('normalizeOpenAiMessages يضمن التبادل الصحيح بين user و assistant', () {
      final msgs = normalizeOpenAiMessages([
        Msg(false, 'مقدمة'),
        Msg(true, 'سؤال 1'),
        Msg(true, 'سؤال 2'),
        Msg(false, 'رد 1'),
        Msg(true, 'سؤال 3'),
      ]);
      expect(msgs.map((m) => m['role']).toList(), ['user', 'assistant', 'user']);
      expect(msgs[0]['content'], 'سؤال 1\nسؤال 2');
    });
  });

  group('assistantSystemPrompt و openTool', () {
    test('لا يحتوي على تعارض لما الأدوات متفعّلة', () {
      final prompt = assistantSystemPrompt(web: false, remind: true);
      expect(prompt, contains('set_reminder'));
      expect(prompt, contains('open_feature'));
      expect(prompt, isNot(contains('ما توعدش بتنفيذ إجراءات خارج المحادثة')));
    });

    test('openTool يشمل find و walk و remind', () {
      final props = (openTool['parameters'] as Map)['properties'] as Map;
      final names = List<String>.from((props['name'] as Map)['enum'] as List);
      expect(names, containsAll(['find', 'walk', 'remind', 'see', 'scam', 'code', 'studio', 'tools']));
    });
  });

  group('extractJsonObject و parseVerdict', () {
    test('يستخرج JSON من بلوك ماركداون أو وسط نص فيه أقواس زيادة', () {
      final a = extractJsonObject('اتفضل النتيجة:\n```json\n{"amount": 150, "type": "كهرباء"}\n```\nبالتوفيق {يا غالي}');
      expect(a['amount'], 150);
      expect(a['type'], 'كهرباء');

      final b = extractJsonObject('ملاحظة {غير JSON} وبعدها {"ok": true, "nested": {"x": 1}} وانتهى');
      expect(b['ok'], isTrue);
      expect((b['nested'] as Map)['x'], 1);
    });

    test('parseVerdict يحلل الردود المغلّفة بالماركداون ويثبت النسبة بين 0 و 100', () {
      final v = parseVerdict('```json\n{"risk": 120, "summary": "نصب واضح", "signs": ["طلب كود", " "], "action": "احظره"}\n```');
      expect(v.risk, 100);
      expect(v.summary, 'نصب واضح');
      expect(v.signs, ['طلب كود']);
      expect(v.action, 'احظره');
    });
  });

  group('FreeSseParser hardening', () {
    test('يتجاهل سطور JSON التالفة بدون كراش ويكمل البث', () {
      final p = FreeSseParser();
      expect(p.addLine('data: {broken json').piece, isNull);
      expect(p.addLine('data: ${jsonEncode({'choices': [{'delta': {'content': 'شغال'}}]})}').piece, 'شغال');
      expect(p.text, 'شغال');
    });

    test('يفصل أداتين متتاليتين حتى لو السيرفر ما بعتش index', () {
      final p = FreeSseParser();
      p.addLine('data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'function': {'name': 'open_feature', 'arguments': '{"name":"see"}'}}]}}]})}') ;
      p.addLine('data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'function': {'name': 'set_reminder', 'arguments': '{"in_seconds":60}'}}]}}]})}') ;
      final calls = p.toolCalls;
      expect(calls.length, 2);
      expect(calls[0].name, 'open_feature');
      expect(calls[0].args, {'name': 'see'});
      expect(calls[1].name, 'set_reminder');
      expect(calls[1].args, {'in_seconds': 60});
    });
  });

  group('dub_plan و expenses resilience', () {
    test('groupLines و schedule و dubFilter شغالين صح', () {
      final lines = <Line>[
        (start: 1.0, end: 3.0, female: false, text: 'أهلاً'),
        (start: 3.5, end: 5.0, female: false, text: 'بيك'),
      ];
      final blocks = groupLines(lines);
      expect(blocks.length, 1);
      final clips = schedule(blocks, [4.0], 10.0);
      expect(clips.length, 1);
      expect(dubFilter(clips), contains('amix=inputs=2'));
    });

    test('expenses يتجاهل التواريخ أو الأرقام البايظة بدون كراش', () {
      final now = DateTime.now().toIso8601String();
      final items = <Map<String, dynamic>>[
        {'at': now, 'amount': 50},
        {'at': 'invalid-date', 'amount': 999},
        {'at': now, 'amount': '25.5'},
        {'at': now, 'amount': 'bad'},
      ];
      final month = thisMonth(items);
      expect(month.length, 3);
      expect(total(month), closeTo(75.5, 0.001));
    });
  });
}
