# الدخول بجوجل (v12)

## 1) Firebase Console (لازم قبل ما تجرب)
1. Authentication > Sign-in method > فعّل Google.
2. هات SHA-1 و SHA-256:

       cd android && ./gradlew signingReport

3. Project settings > تطبيق الأندرويد > Add fingerprint.
   للنشر ضيف كمان بصمة "App signing key" من Play Console.
4. نزّل google-services.json الجديد وحطه في android/app (أو شغّل flutterfire configure تاني).

## 2) التطبيق
    flutter pub add google_sign_in
    flutter analyze
    npx wrangler deploy
    flutter run --dart-define=SERVER_URL=https://اسم-الworker.workers.dev

لو ظهر "serverClientId must be provided" ضيف:
    --dart-define=GOOGLE_CLIENT_ID=الـWeb client ID

انسخ kotlin/MainActivity.kt من جديد (وسيب سطر package بتاعك).
حسابك القديم بنفس الإيميل بيفضل زي ما هو. ممكن بعدها تقفل Email/Password من Firebase.

## 3) جرّب
1. دخول وخروج ودخول بحساب تاني.
2. شات بمفتاح ومن غيره: الكلام يظهر بالتدريج، وزرار الإيقاف شغال.
3. بعد "توليد صورة" اكتب رسالة عادية: ترد كلام.
4. "اتصل بيا بعد دقيقة" والموبايل مقفول: بعد ما تقفل المكالمة المحادثات ما تبانش.
