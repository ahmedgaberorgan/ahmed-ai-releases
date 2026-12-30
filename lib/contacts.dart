import 'package:flutter_contacts/flutter_contacts.dart';

import 'ocr.dart';

/// اسم الرقم بالكلام، عشان يتقال رقم رقم
const _spoken = {
  '0': 'صفر',
  '1': 'واحد',
  '2': 'اتنين',
  '3': 'تلاتة',
  '4': 'أربعة',
  '5': 'خمسة',
  '6': 'ستة',
  '7': 'سبعة',
  '8': 'تمانية',
  '9': 'تسعة',
  '+': 'زائد',
};

/// بيقول الرقم رقم رقم
String spellDigits(String text) => text
    .split('')
    .map((c) => _spoken[c] ?? c)
    .where((s) => s.trim().isNotEmpty)
    .join(' ');

/// كارت شخصي اتقرا من صورة
class ContactCard {
  ContactCard({this.name, this.title, this.company, this.phone, this.email});
  String? name, title, company, phone, email;

  bool get hasContact => phone != null || email != null;

  /// اللي هيتقال، والتليفون والإيميل بيتقالوا بوضوح بالصوت العربي
  String get spoken {
    final parts = <String>[];
    if (name != null) parts.add('الاسم: $name');
    if (title != null) parts.add('الوظيفة: $title');
    if (company != null) parts.add('الشركة: $company');
    if (phone != null) parts.add('التليفون: ${spellDigits(phone!)}');
    if (email != null) parts.add('الإيميل: ${email!.replaceAll('@', ' آت ').replaceAll('.', ' دوت ')}');
    return parts.isEmpty ? '' : parts.join('، ');
  }
}

final _email = RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+');
final _phone = RegExp(r'(?:\+?20|0020|0)?1[0125][\s-]?\d{4}[\s-]?\d{4}');
final _looseDigits = RegExp(r'[\d\s+-]{8,}');
final _urlOrLabel = RegExp(
  r'^(?:www\.|https?://|tel\b|mob(?:ile)?\b|fax\b|phone\b|email\b|e-?mail\b|ت\s*:|تليفون|موبايل|هاتف|فاكس|بريد|العنوان|address\b)',
  caseSensitive: false,
);
final _hasLetter = RegExp(r'[\u0600-\u06FFa-zA-Z]');

/// بيطلّع بيانات الكارت من الكلام المقروء. أي حاجة مش واضحة بتفضل null.
ContactCard? parseCard(Read read) {
  final text = '${read.latin}\n${read.arabic}';
  final digits = fixDigits(text);
  final card = ContactCard();

  final mail = _email.firstMatch(digits);
  if (mail != null) card.email = mail.group(0);

  final phone = _phone.firstMatch(digits.replaceAll(RegExp(r'\s+'), ' '));
  if (phone != null) {
    var number = phone.group(0)!.replaceAll(RegExp(r'[\s-]'), '');
    if (number.startsWith('0020')) {
      number = '0${number.substring(4)}';
    } else if (number.startsWith('+20')) {
      number = '0${number.substring(3)}';
    } else if (number.startsWith('20') && number.length == 12) {
      number = '0${number.substring(2)}';
    }
    if (number.length == 10 && number.startsWith('1')) number = '0$number';
    if (number.length >= 10) card.phone = number;
  } else {
    final loose = _looseDigits.firstMatch(digits);
    if (loose != null) {
      final number = loose.group(0)!.replaceAll(RegExp(r'[^\d+]'), '');
      if (number.length >= 8) card.phone = number; // مش متأكد إنه تليفون، بيتقال زي ما هو
    }
  }

  // الاسم عادة أكبر سطر، وبنستبعد الروابط وأسماء الحقول زي Mobile وTel وهاتف
  final rawCandidates = <String>[
    for (final line in read.arabicLines) line,
    for (final line in read.lines) line.text.trim(),
  ];
  final seen = <String>{};
  final lines = <String>[];
  for (final s in rawCandidates) {
    if (s.isEmpty || s.contains('@') || _looseDigits.hasMatch(s)) continue;
    if (_urlOrLabel.hasMatch(s)) continue;
    if (RegExp(r'\.(com|net|org|eg|io|co)\b', caseSensitive: false).hasMatch(s)) continue;
    if (!_hasLetter.hasMatch(s)) continue;
    if (seen.add(s)) lines.add(s);
  }

  if (lines.isNotEmpty) card.name = lines.first;
  if (lines.length > 1) card.title = lines[1];
  if (lines.length > 2) card.company = lines[2];

  if (card.name == null && !card.hasContact) return null;
  return card;
}

/// الحفظ بيطلب الإذن في اللحظة دي بس، مش وانت بتفتح التطبيق
Future<String> saveCard(ContactCard card) async {
  try {
    final status = await FlutterContacts.permissions.request(PermissionType.readWrite);
    if (status != PermissionStatus.granted && status != PermissionStatus.limited) {
      return 'مش هقدر أحفظ من غير إذن جهات الاتصال. تقدر تسمح بيه من إعدادات الموبايل';
    }
    final contact = Contact(
      displayName: card.name ?? card.phone ?? card.email ?? 'من الكارت',
      phones: [if (card.phone != null) Phone(number: card.phone!)],
      emails: [if (card.email != null) Email(address: card.email!)],
      organizations: [
        if (card.company != null || card.title != null)
          Organization(name: card.company, jobTitle: card.title),
      ],
    );
    await FlutterContacts.create(contact);
    return 'اتحفظ في جهات الاتصال';
  } catch (e) {
    return 'ما قدرتش أحفظ الكارت: $e';
  }
}
