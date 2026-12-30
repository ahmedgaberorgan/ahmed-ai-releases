# الاشتراك

1. flutter pub add in_app_purchase
2. اعمل حساب مطوّر في Google Play Console، وبعده حساب تاجر (Payments profile) فيه بيانات البنك.
3. ارفع نسخة على Internal testing.
4. من Monetize > Subscriptions اعمل اشتراك الـ ID بتاعه premium_monthly، وحدد السعر وفعّله.
5. ضيف إيميلك في License testing عشان تجرب من غير دفع.
6. انسخ firestore.rules من جديد واعمل Publish.

قبل النشر: محتاج صفحة سياسة خصوصية، ورابط لمسح الحساب من الويب.
