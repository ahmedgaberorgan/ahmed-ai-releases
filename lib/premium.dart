import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'api.dart';

const productId = 'premium_monthly';
final premium = ValueNotifier<bool>(kDebugMode); // مفتوح في نسخة التجربة بس

String? purchaseToken;

void initBilling() {
  final store = InAppPurchase.instance;
  store.purchaseStream.listen((list) async {
    for (final p in list) {
      if (p.productID == productId &&
          (p.status == PurchaseStatus.purchased || p.status == PurchaseStatus.restored)) {
        premium.value = true;
        purchaseToken = p.verificationData.serverVerificationData;
      }
      if (p.pendingCompletePurchase) await store.completePurchase(p);
    }
  });
  store.restorePurchases().catchError((_) {});
}

Future<void> subscribe() async {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) throw 'سجل دخول الأول';
  final store = InAppPurchase.instance;
  if (!await store.isAvailable()) throw 'المتجر مش متاح';
  final found = await store.queryProductDetails({productId});
  if (found.productDetails.isEmpty) throw 'الاشتراك لسه مش متسجل في Google Play';
  await store.buyNonConsumable(purchaseParam: PurchaseParam(
      productDetails: found.productDetails.first, applicationUserName: uid));
}

/// فيديو من وصف مكتوب بس (من غير صور أشخاص)
Future<String> makeVideo(String prompt) async {
  if (prompt.trim().isEmpty) throw 'اكتب وصف الفيديو الأول';
  final headers = {'x-goog-api-key': await keyOf('Gemini'), 'Content-Type': 'application/json'};
  final start = await http
      .post(Uri.parse('$geminiBase/models/veo-3.1-generate-preview:predictLongRunning'),
          headers: headers, body: jsonEncode({'instances': [{'prompt': prompt}]}))
      .timeout(wait);
  final name = decode(start)['name'];
  if (name is! String || !name.startsWith('operations/')) throw 'استجابة غير متوقعة من الخدمة';
  for (var i = 0; i < 60; i++) {
    await Future.delayed(const Duration(seconds: 10));
    final op = decode(await http.get(Uri.parse('$geminiBase/$name'), headers: headers).timeout(wait));
    if (op['done'] != true) continue;
    final samples = op['response']?['generateVideoResponse']?['generatedSamples'];
    if (samples == null) throw 'الطلب اترفض أو فشل، غيّر الوصف';
    final videoUri = Uri.parse('${samples[0]['video']['uri']}');
    if (videoUri.scheme != 'https' ||
        (!videoUri.host.endsWith('.googleapis.com') && videoUri.host != 'googleapis.com')) {
      throw 'رابط الفيديو غير موثوق';
    }
    final file = await http.get(videoUri, headers: headers).timeout(long);
    if (file.statusCode != 200) throw 'تحميل الفيديو فشل';
    final path = '${(await getTemporaryDirectory()).path}/ai_${DateTime.now().millisecondsSinceEpoch}.mp4';
    await File(path).writeAsBytes(file.bodyBytes);
    return path;
  }
  throw 'الفيديو أخد وقت طويل';
}

class PremiumSection extends StatefulWidget {
  const PremiumSection({super.key});
  @override
  State<PremiumSection> createState() => _PremiumSectionState();
}

class _PremiumSectionState extends State<PremiumSection> {
  final prompt = TextEditingController();
  bool busy = false;

  @override
  void dispose() {
    prompt.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() job) async {
    setState(() => busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: premium,
        builder: (_, paid, __) => Column(children: [
          if (!paid) FilledButton(onPressed: busy ? null : () => run(subscribe), child: const Text('اشترك في المميز')),
          TextField(controller: prompt, maxLines: 3, decoration: const InputDecoration(labelText: 'اوصف الفيديو (كرتون أو مشهد)')),
          FilledButton(
              onPressed: !paid || busy
                  ? null
                  : () => run(() async {
                        final path = await makeVideo(prompt.text.trim());
                        await SharePlus.instance.share(ShareParams(files: [XFile(path)]));
                      }),
              child: const Text('اعمل الفيديو')),
          if (busy) const LinearProgressIndicator(),
        ]),
      );
}
