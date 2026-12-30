# استوديو الدبلجة

1. اعمل حساب على modal.com (30 دولار رصيد مجاني شهرياً، وبيطلب كارت).
   من Settings > Usage and Billing حط حد صرف.
2. على الكمبيوتر، جوه الفولدر ده:

       pip install modal
       modal setup
       FIREBASE_PROJECT_ID=اسم-مشروعك modal deploy dub_modal.py

   على ويندوز PowerShell:  $env:FIREBASE_PROJECT_ID="اسم-مشروعك"; modal deploy dub_modal.py
3. خد الرابط اللي هيطلع وابني التطبيق بـ:  --dart-define=DUB_URL=https://...modal.run

أول طلب بيتأخر كام دقيقة (تحميل الموديلات).
متحطش الرابط غير في تطبيقك: كل مستخدم ليه دقيقتين في الأسبوع (WEEKLY_MINUTES)، والرصيد بتاعك انت.
