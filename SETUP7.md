# الميزات الجديدة

مفيش packages جديدة.

## 1) MainActivity
بدّل الملف بـ kotlin/MainActivity.kt وسيب سطر الـ package بتاعك زي ما هو.
لازم تنسخه كله، وطبّق SETUP3 و SETUP2 لو لسه.

## 2) android/app/src/main/AndroidManifest.xml
الملف الجاهز في manifest/AndroidManifest.xml، انسخه مكان القديم وخلاص. التفاصيل للمعرفة بس:

قبل <application:

    <uses-permission android:name="android.permission.INTERNET"/>
    <uses-permission android:name="android.permission.RECORD_AUDIO"/>
    <uses-permission android:name="android.permission.CAMERA"/>

على <activity> غيّر launchMode لـ:

    android:launchMode="singleTask"

وجوه <activity> ضيف:

    <intent-filter>
        <action android:name="android.intent.action.SEND"/>
        <category android:name="android.intent.category.DEFAULT"/>
        <data android:mimeType="text/plain"/>
        <data android:mimeType="image/*"/>
        <data android:mimeType="audio/*"/>
    </intent-filter>

## 3) جرّب بالترتيب
1. flutter analyze
2. + في الشات > مصاريفي > اكتب "صرفت 50 مواصلات"
3. صوّر فاتورة، واقسم الحساب
4. من واتساب: دوس مطوّلاً على رسالة أو فويس > مشاركة > التطبيق
5. ملخص الصبح: اختار ميعاد بعد دقيقتين واقفل التطبيق
6. flutter build apk --release وجرّب النسخة دي كمان
