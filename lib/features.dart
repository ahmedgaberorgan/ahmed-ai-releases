import 'live.dart';
import 'package:flutter/material.dart';
import 'bill.dart';
import 'brief.dart';
import 'coder.dart';
import 'expenses.dart';
import 'extra.dart' show ExtraPage, Part;
import 'main.dart' show navigator;
import 'scam.dart';
import 'see.dart';
import 'share.dart';
import 'split.dart';

/// الشات بيطلب من الشاشة الرئيسية تغيّر التبويب
final openTab = ValueNotifier<int?>(null);
const _tabs = {'studio': ('استوديو الصوت', 1), 'tools': ('الأدوات', 2)};

/// الحاجات اللي المستخدم يقدر يطلب يفتحها بالكلام في الشات
final Map<String, (String, Widget Function())> _features = {
  'montage': ('المونتاج', () => const ExtraPage(Part.montage)),
  'video': ('فيديو من وصف', () => const ExtraPage(Part.video)),
  'learn': ('التدريب والمذاكرة', () => const ExtraPage(Part.learn)),
  'remind': ('تذكير ومكالمة', () => const ExtraPage(Part.remind)),
  'code': ('البرمجة', () => const CoderPage()),
  'expenses': ('مصاريفي', () => const ExpensesPage()),
  'bill': ('تصوير الفاتورة', () => const BillPage()),
  'split': ('تقسيم الحساب', () => const SplitPage()),
  'scam': ('كاشف النصب', () => const ScamPage()),
  'find': ('فين الحاجة', () => const LivePage(assist: 'find')),
  'walk': ('مساعدة المكفوفين للمشي', () => const LivePage(assist: 'walk')),
  'brief': ('ملخص الصبح', () => const BriefPage()),
  'reply': ('الرد بدالك', () => const SharePage()),
  'see': ('إيه قدامي واقرالي', () => const SeePage()),
};

final openTool = {
  'name': 'open_feature',
  'description': 'يفتح شاشة من التطبيق. montage مونتاج فيديو، video عمل فيديو من وصف، learn تدريب ومذاكرة، '
      'remind شاشة التذكيرات والمكالمات، code برمجة وملفات كود، studio استوديو الصوت (شيل المغني أو الموسيقى)، '
      'tools أدوات (ملخص الاجتماعات ودبلجة الفيديو)، expenses المصاريف، bill تصوير فاتورة، split تقسيم الحساب، '
      'scam فحص رسالة نصب، find فين الحاجة (للبحث بالكاميرا)، walk وضع المشي للمكفوفين، brief ملخص الصبح، '
      'reply رد على رسالة، see إيه قدامي واقرالي وقراءة الفلوس (للمكفوفين)',
  'parameters': {
    'type': 'OBJECT',
    'properties': {
      'name': {'type': 'STRING', 'enum': [..._features.keys, ..._tabs.keys]}
    },
    'required': ['name']
  }
};

String openFeature(Map args) {
  final rawName = '${args['name'] ?? ''}'.trim().toLowerCase();
  final feature = _features[rawName];
  final nav = navigator.currentState;
  // الاستوديو والأدوات تبويبات: بنروح لهم بدل ما نفتح نسخة تانية تضيع شغلها لما ترجع
  final tab = _tabs[rawName];
  if (tab != null && nav != null) {
    nav.popUntil((r) => r.isFirst);
    openTab.value = null;
    openTab.value = tab.$2;
    return 'فتحتلك ${tab.$1}';
  }
  if (feature == null || nav == null) return 'معرفتش أفتحها، هتلاقيها في زرار +';
  nav.push(MaterialPageRoute(builder: (_) => feature.$2()));
  return 'فتحتلك ${feature.$1}';
}
