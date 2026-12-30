# مشاركة الشاشة

1. افتح android/app/src/main/kotlin/.../MainActivity.kt وانسخ أول سطر فيه (package ...).
2. بدّل محتوى الملف بـ kotlin/MainActivity.kt، وحط سطر الـ package بتاعك مكان أول سطر.
3. في AndroidManifest.xml قبل <application:

       <uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
       <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION"/>
       <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MICROPHONE"/>

4. وجوه <application>:

       <service android:name=".ScreenService" android:exported="false"
           android:foregroundServiceType="mediaProjection|microphone"/>

أثناء المكالمة دوس زرار المشاركة، وافق، وبعدين افتح أي تطبيق.
تنبيه: كل اللي على الشاشة بيتبعت لجوجل، فاقفل المشاركة قبل الباسوردات والبنوك.
