# تشغيل الحسابات والأمان

1. اعمل مشروع في Firebase، وفعّل Authentication (Email/Password) و Firestore.
2. جوه فولدر المشروع:

       flutter pub add firebase_core firebase_auth cloud_firestore firebase_app_check
       dart pub global activate flutterfire_cli
       flutterfire configure

3. انسخ محتوى firestore.rules في Firestore > Rules واعمل Publish.
4. سجّل حسابك من التطبيق، وبعدين في Firestore اعمل collection اسمها admins، وفيها document اسمه الـ UID بتاعك.
5. في App Check سجّل التطبيق بـ Play Integrity (محتاج SHA-256). فعّل Enforce بعد ما تتأكد إن نسختك من المتجر شغالة.
6. للنشر:

       flutter build appbundle --obfuscate --split-debug-info=symbols

ملاحظة: الحظر بيمنع الحساب من التطبيق وقاعدة البيانات، لكن طالما كل مستخدم بمفتاحه، نسخة متعدلة من التطبيق ممكن تتخطاه. المنع الكامل محتاج سيرفر.
