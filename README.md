# مساعدك الذكي - النسخة المجانية (من غير سيرفر)

كل مستخدم بياخد مفتاح Gemini مجاني بحساب جوجل بتاعه من أول شاشة. أنت ما بتدفعش حاجة.

## التشغيل
    flutter create ai_app        # أو مشروعك الحالي، وانسخ فولدر lib
    flutter pub add http image_picker record path_provider flutter_secure_storage url_launcher camera
    flutter pub add flutter_pcm_sound gpt_markdown archive file_selector audioplayers share_plus ffmpeg_kit_flutter_new

`android/app/src/main/AndroidManifest.xml` قبل `<application`:

    <uses-permission android:name="android.permission.INTERNET"/>
    <uses-permission android:name="android.permission.RECORD_AUDIO"/>
    <uses-permission android:name="android.permission.CAMERA"/>
    <queries>
      <intent>
        <action android:name="android.intent.action.VIEW"/>
        <data android:scheme="https"/>
      </intent>
    </queries>

`minSdk` = 24، وامسح فولدر `test` اللي `flutter create` بيعمله (بيطلع خطأ وهمي)، وبعدين `flutter run`.

## المجاني والمدفوع
| مجاني بمفتاح Gemini | محتاج حاجة تانية |
|---|---|
| الشات، المكالمة، الكاميرا، تحليل الصور، الإملاء، ملخص الاجتماعات، كاريوكي سريع، حفظ المحادثات | الكلمات على الشاشة: مفتاح Groq |
| | الفصل الاحترافي، صوتك على الأغنية، الدبلجة: مفتاح ElevenLabs (غالباً مدفوع) |
| | توليد الصور والبحث في الويب: ممكن يطلبوا فوترة من جوجل |

حدود الباقة المجانية بتتغير، وكل مستخدم له حصته.
