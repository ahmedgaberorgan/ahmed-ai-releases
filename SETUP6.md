# السيرفر (Cloudflare Workers) والإضافات

1. flutter pub add file_picker url_launcher
2. اعمل حساب Cloudflare، و Worker جديد، والصق فيه server/worker.js.
3. اعمل KV namespace واربطه بالـ Worker باسم LIMITS.
4. في Settings > Variables ضيف كـ Secrets:
   GEMINI_KEY, FIREBASE_WEB_KEY, PROJECT_ID, PACKAGE_NAME, SA_EMAIL, SA_PRIVATE_KEY
5. SA_EMAIL و SA_PRIVATE_KEY من Service Account في Google Cloud. فعّل Google Play Android Developer API،
   وضيف الإيميل ده في Play Console > Users and permissions بصلاحية البيانات المالية.
6. flutter run --dart-define=SERVER_URL=https://اسم-الworker.workers.dev

المفتاح والملف السري ما يتحطوش في التطبيق ولا على GitHub.
