# الموديل المجاني (Gemma 4) والدخول من غير مفتاح

الشغل ده بيتعمل على Worker واحد (server/worker.js)، وبدل APP_KEY بيتأكد من حساب Firebase.

## 1) السيرفر (من فولدر المشروع)

    npx wrangler login
    npx wrangler kv namespace create LIMITS

حط الـ id اللي هيطلع في wrangler.jsonc، ولو عندك Worker قديم اكتب اسمه في name
(ولو عندك KV namespace اسمه LIMITS قبل كده استخدم الـ id بتاعه بدل ما تعمل جديد). بعدين:

    npx wrangler secret put FIREBASE_WEB_KEY
    npx wrangler secret put PROJECT_ID
    npx wrangler deploy

للمشتركين بس (SETUP4): GEMINI_KEY, PACKAGE_NAME, SA_EMAIL, SA_PRIVATE_KEY بنفس الطريقة.

## 2) التطبيق

    flutter analyze
    flutter run --dart-define=SERVER_URL=https://اسم-الworker.workers.dev

ونفس الـ --dart-define مع flutter build. من غيره التطبيق بيشتغل بالطريقة القديمة (مفتاح في الأول).

## 3) جرّب
1. حساب جديد من غير مفتاح: الشات يرد والكلام يظهر بالتدريج.
2. ابعت صورة واسأل عنها.
3. دوس "توليد صورة": المفروض تطلع شاشة المفتاح.

## الحدود
FREE_PER_USER و FREE_GLOBAL في wrangler.jsonc. حصة Cloudflare المجانية 10,000 Neurons في اليوم للحساب كله.

## قبل النشر
سياسة الخصوصية لازم تقول إن رسائل الوضع المجاني بتعدي على Cloudflare.
