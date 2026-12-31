// المفاتيح هنا بس. الموديل المجاني لكل مستخدم مسجل، و Gemini للمشتركين الحقيقيين بس
const b64 = (s) => btoa(s).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');

async function googleToken(env) {
  const now = Math.floor(Date.now() / 1000);
  const body = b64(JSON.stringify({ alg: 'RS256', typ: 'JWT' })) + '.' + b64(JSON.stringify({
    iss: env.SA_EMAIL, scope: 'https://www.googleapis.com/auth/androidpublisher',
    aud: 'https://oauth2.googleapis.com/token', iat: now, exp: now + 3600 }));
  const pem = env.SA_PRIVATE_KEY.replace(/-----[^-]+-----|\\n|\s/g, '');
  const key = await crypto.subtle.importKey('pkcs8', Uint8Array.from(atob(pem), c => c.charCodeAt(0)),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', key, new TextEncoder().encode(body));
  const jwt = body + '.' + b64(String.fromCharCode(...new Uint8Array(sig)));
  const r = await fetch('https://oauth2.googleapis.com/token', { method: 'POST',
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: jwt }) });
  if (!r.ok) throw new Error(`google token ${r.status}`);
  const j = await r.json();
  if (!j?.access_token) throw new Error('google token missing access_token');
  return j.access_token;
}

const no = (status, error) => Response.json({ error: { message: error } }, { status });

export function parseBearer(header) {
  const m = /^Bearer\s+(\S+)$/i.exec(String(header || '').trim());
  return m ? m[1] : '';
}

const FREE_MODEL = '@cf/google/gemma-4-26b-a4b-it';
const BASE_SYSTEM = 'أنت "مساعدي"، مساعد ذكي عملي وموثوق. رد بنفس لغة ولهجة المستخدم، ولو بيكتب بالمصري رد بالمصري الطبيعي. ' +
  'ادخل في الإجابة مباشرة بوضوح وتنظيم من غير مقدمات طويلة ولا حشو. لو مش متأكد من معلومة قول كده وما تخترعش.';

const REMINDER = {
  name: 'set_reminder',
  description: 'يظبط تذكير أو اتصال. للوقت النسبي استخدم in_seconds، ولساعة محددة hour و minute بنظام 24 ساعة',
};
const reminderProps = (s, i, b) => ({
  in_seconds: { type: i }, hour: { type: i }, minute: { type: i }, text: { type: s }, call: { type: b },
  puzzle: { type: b, description: 'true بس لو المستخدم طلب بنفسه مسألة حسابية عشان يصحى' },
});
const sanitizeNow = (now) => String(now ?? '').replace(/[\r\n\t]+/g, ' ').trim().slice(0, 40);

export function buildSystemPrompt({ web = false, remind = false, now = '' } = {}) {
  const parts = [BASE_SYSTEM];
  if (web) {
    parts.push('معاك بحث جوجل المباشر: اعتمد على نتايج البحث في الأخبار والمعلومات الحديثة بدقة.');
  } else {
    parts.push('أنت غير متصل بالإنترنت المباشر في الوضع ده.');
  }
  if (remind && !web) {
    parts.push(
      'معاك أداتين: set_reminder للتذكير والمكالمة، و open_feature لفتح شاشة من التطبيق. ' +
      'لما المستخدم يطلب يعمل حاجة ليها شاشة افتحها بالأداة، والسؤال العادي جاوب عليه من غير ما تفتح حاجة. ' +
      'ما توعدش بمكالمة أو تذكير من غير ما تستخدم الأداة. الوقت دلوقتي: ' + sanitizeNow(now)
    );
  } else if (!web) {
    parts.push('ما توعدش بحاجة مش قادر تعملها، زي مكالمة أو مونتاج أو إرسال رسالة.');
  }
  return parts.join(' ');
}

const OPEN = {
  name: 'open_feature',
  description: 'يفتح شاشة من التطبيق. montage مونتاج فيديو، video عمل فيديو من وصف، learn تدريب ومذاكرة، ' +
    'remind التذكيرات والمكالمات، code برمجة وملفات كود، studio استوديو الصوت، tools أدوات، expenses المصاريف، ' +
    'bill تصوير فاتورة، split تقسيم الحساب، scam فحص رسالة نصب، find فين الحاجة، walk وضع المشي للمكفوفين، ' +
    'brief ملخص الصبح، reply رد على رسالة، see إيه قدامي واقرالي وقراءة الفلوس',
};
export const openProps = (s) => ({
  name: {
    type: s,
    enum: ['montage', 'video', 'learn', 'remind', 'code', 'studio', 'tools', 'expenses', 'bill', 'split', 'scam', 'find', 'walk', 'brief', 'reply', 'see'],
  },
});

/** بنقبل من التطبيق رسائل المستخدم والمساعد بس، ونظبط ترتيب الأدوار (user/assistant متبادلة) عشان قالب Gemma 4 ما يرفضهاش */
export function freeMessages(data) {
  if (!Array.isArray(data.messages)) return null;
  const rawList = data.messages.slice(-12)
    .filter(m => m && ['user', 'assistant'].includes(m.role) && typeof m.content === 'string' && m.content.trim());
  // حذف أي رسالة assistant في البداية ودمج الرسائل المتتالية من نفس الدور
  const list = [];
  for (const m of rawList) {
    if (list.length === 0 && m.role !== 'user') continue;
    const prev = list.at(-1);
    if (prev && prev.role === m.role) {
      prev.content = `${prev.content}\n${m.content}`;
    } else {
      list.push({ role: m.role, content: m.content });
    }
  }
  const last = list.at(-1);
  if (!last || last.role !== 'user' || !last.content.trim()) return null;
  if (last.content.length > 12000) return 'long';
  const out = [];
  let room = 24000;
  for (let i = list.length - 1; i >= 0 && room > 0; i--) {
    const content = list[i].content.slice(0, Math.min(12000, room));
    room -= content.length;
    out.unshift({ role: list[i].role, content });
  }
  // بعد القص، نضمن إنها لسه بتبدأ بـ user
  while (out.length > 1 && out[0].role !== 'user') out.shift();
  if (typeof data.image === 'string' && data.image.trim()) {
    const rawImage = data.image.trim();
    const match = /^data:(image\/(?:jpeg|png|webp));base64,(.+)$/i.exec(rawImage);
    const mime = match ? match[1].toLowerCase() : 'image/jpeg';
    const b64Data = (match ? match[2] : rawImage).replace(/\s+/g, '');
    if (b64Data.length > 3_500_000) return 'long';
    out[out.length - 1].content = [
      { type: 'text', text: out[out.length - 1].content },
      { type: 'image_url', image_url: { url: `data:${mime};base64,${b64Data}` } },
    ];
  }
  const systemText = buildSystemPrompt({ web: false, remind: data.remind === true, now: data.now });
  return [{ role: 'system', content: systemText }, ...out];
}

/** حد لكل مستخدم وحد للكل. العداد في KV تقريبي لو الطلبات جت في نفس اللحظة */
async function free(data, uid, env) {
  const messages = freeMessages(data);
  if (messages === 'long') return no(413, 'النص أو الصورة كبيرة على الموديل المجاني');
  if (!messages) return no(400, 'طلب غلط');
  const today = new Date().toISOString().slice(0, 10);
  const mine = `free:${uid}:${today}`, all = `free:all:${today}`;
  const used = Number(await env.LIMITS.get(mine)) || 0;
  const total = Number(await env.LIMITS.get(all)) || 0;
  if (used >= Number(env.FREE_PER_USER || 20)) return no(429, 'خلصت رسائلك المجانية النهارده. ضيف مفتاح Gemini من الإعدادات أو ارجع بكرة');
  if (total >= Number(env.FREE_GLOBAL || 300)) return no(429, 'الموديل المجاني مشغول النهارده. ضيف مفتاح Gemini من الإعدادات أو ارجع بكرة');
  const extra = {};
  if (data.remind === true) {
    extra.tools = [{ type: 'function', function: { ...REMINDER,
      parameters: { type: 'object', properties: reminderProps('string', 'integer', 'boolean') } } },
      { type: 'function', function: { ...OPEN,
        parameters: { type: 'object', properties: openProps('string'), required: ['name'] } } }];
  }
  let stream;
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      // التفكير مقفول: وهو شغال الرد بيتأخر وممكن ياكل كل الـ max_tokens ويرجع فاضي
      stream = await env.AI.run(FREE_MODEL,
        { messages, stream: true, max_tokens: 2048, chat_template_kwargs: { enable_thinking: false }, ...extra });
      break;
    } catch (e) {
      console.error('AI', attempt, e);
      if (attempt === 1) return no(502, 'الموديل المجاني مش متاح دلوقتي، جرّب بعد شوية');
    }
  }
  const ttl = { expirationTtl: 172800 };
  // بنخصم من الحصة بعد ما الموديل يقبل الطلب، وKV ما يوقعش الطلب لو رفض كتابة سريعة
  await env.LIMITS.put(mine, String(used + 1), ttl).catch(() => {});
  await env.LIMITS.put(all, String(total + 1), ttl).catch(() => {});
  if (stream instanceof ReadableStream) {
    return new Response(stream, { headers: { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' } });
  }
  const payload = `data: ${JSON.stringify(stream ?? {})}\n\ndata: [DONE]\n\n`;
  return new Response(payload, { headers: { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' } });
}

export default {
  async fetch(req, env) {
    // أي خطأ غير متوقع يرجع برسالة مفهومة للمستخدم بدل تسريب تفاصيل داخلية
    try {
      return await handle(req, env);
    } catch (e) {
      console.error('SERVER', e);
      return no(500, 'حصلت مشكلة مؤقتة في السيرفر، جرّب تاني بعد شوية');
    }
  }
};

async function handle(req, env) {
    if (req.method !== 'POST') return no(405, 'POST only');
    const idToken = parseBearer(req.headers.get('Authorization'));
    if (!idToken) return no(401, 'سجل دخول');
    const raw = await req.text();
    if (raw.length > 4_000_000) return no(413, 'الطلب كبير');
    let data;
    try { data = JSON.parse(raw); } catch { return no(400, 'طلب غلط'); }
    if (!data || typeof data !== 'object' || Array.isArray(data)) return no(400, 'طلب غلط');

    // 1) المستخدم حقيقي ومأكد إيميله
    const look = await fetch(`https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=${env.FIREBASE_WEB_KEY}`,
      { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ idToken }) });
    if (look.status >= 500) return no(503, `مشكلة في خدمة تسجيل الدخول (${look.status})`);
    const user = look.ok && (await look.json()).users?.[0];
    if (!user || !user.localId || !user.emailVerified) return no(401, 'سجل دخول');

    // 2) مش محظور (نحظر فقط لو banned === true بدل !== false عشان ما نحظرش مستخدمين بالغلط)
    const doc = await fetch(`https://firestore.googleapis.com/v1/projects/${env.PROJECT_ID}/databases/(default)/documents/users/${user.localId}`,
      { headers: { Authorization: `Bearer ${idToken}` } });
    // المستند الغايب (404) معناه مستخدم جديد مش محظور، مش عطل في السيرفر
    if (doc.status !== 404 && !doc.ok) return no(503, `السيرفر مقدرش يقرا حسابك من قاعدة البيانات (${doc.status})`);
    if (doc.ok && (await doc.json()).fields?.banned?.booleanValue === true) return no(403, 'الحساب موقوف');

    // الموديل المجاني: أي مستخدم مأكد إيميله ومش محظور، من غير اشتراك ولا مفتاح
    if (data.free === true) {
      // قفل الحسابات الوهمية: لما FREE_GOOGLE_ONLY تبقى "true" المجاني لحسابات جوجل بس
      if (env.FREE_GOOGLE_ONLY === 'true' && !user.providerUserInfo?.some(p => p.providerId === 'google.com')) {
        return no(403, 'الموديل المجاني محتاج تسجيل دخول بجوجل');
      }
      return free(data, user.localId, env);
    }

    // 3) اشتراكه شغال وبتاعه هو
    if (typeof data.purchaseToken !== 'string' || !data.purchaseToken.trim()) return no(402, 'محتاج اشتراك');
    if (!Array.isArray(data.contents) || data.contents.length === 0) return no(400, 'طلب غلط');
    const subRes = await fetch(`https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${env.PACKAGE_NAME}/purchases/subscriptionsv2/tokens/${encodeURIComponent(data.purchaseToken.trim())}`,
      { headers: { Authorization: `Bearer ${await googleToken(env)}` } });
    if (subRes.status === 400 || subRes.status === 404 || subRes.status === 410) return no(402, 'محتاج اشتراك');
    if (!subRes.ok) return no(503, `السيرفر مقدرش يتأكد من الاشتراك (${subRes.status})`);
    const sub = await subRes.json();
    const live = ['SUBSCRIPTION_STATE_ACTIVE', 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD', 'SUBSCRIPTION_STATE_CANCELED'].includes(sub.subscriptionState)
      && sub.lineItems?.some(i => i.productId === 'premium_monthly' && Date.parse(i.expiryTime) > Date.now());
    if (!live || sub.externalAccountIdentifiers?.obfuscatedExternalAccountId !== user.localId) return no(402, 'محتاج اشتراك');

    // 4) حد يومي عشان فاتورتك (LIMITS = KV)
    const day = `${user.localId}:${new Date().toISOString().slice(0, 10)}`;
    const used = Number(await env.LIMITS.get(day)) || 0;
    if (used >= 50) return no(429, 'خلصت طلبات النهارده');

    const web = data.web === true;
    const useRemind = data.remind === true && !web;
    const baseBody = {
      contents: data.contents,
      systemInstruction: { parts: [{ text: buildSystemPrompt({ web, remind: useRemind, now: data.now }) }] },
      ...(web && { tools: [{ google_search: {} }] }),
      ...(useRemind && {
        tools: [{ functionDeclarations: [{ ...REMINDER,
          parameters: { type: 'OBJECT', properties: reminderProps('STRING', 'INTEGER', 'BOOLEAN') } },
          { ...OPEN, parameters: { type: 'OBJECT', properties: openProps('STRING'), required: ['name'] } }] }],
      }),
    };
    const geminiModels = [
      { id: 'gemini-4-hydrogen', timeoutMs: 15000, lowThinking: true },
      { id: 'gemini-3.8-flash', timeoutMs: 15000, lowThinking: true },
      { id: 'gemini-3.5-flash-lite', timeoutMs: 20000, lowThinking: false },
    ];
    let r;
    for (const m of geminiModels) {
      try {
        r = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${m.id}:generateContent`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'x-goog-api-key': env.GEMINI_KEY },
          body: JSON.stringify({
            ...baseBody,
            ...(m.lowThinking && { generationConfig: { thinkingConfig: { thinkingLevel: 'low' } } }),
          }),
          signal: AbortSignal.timeout(m.timeoutMs),
        });
        if (r.ok || ![429, 500, 502, 503, 504].includes(r.status)) break;
        console.error('GEMINI fallback', m.id, r.status);
      } catch (e) {
        console.error('GEMINI timeout/error', m.id, e);
        r = null;
      }
    }
    if (!r) return no(503, 'الموديل عليه ضغط دلوقتي، جرّب تاني بعد شوية');
    if (r.ok) await env.LIMITS.put(day, String(used + 1), { expirationTtl: 172800 }).catch(() => {});
    if ([503, 502, 504].includes(r.status)) {
      return no(r.status, 'الموديل عليه ضغط دلوقتي، جرّب تاني بعد شوية');
    }
    return new Response(r.body, { status: r.status, headers: { 'Content-Type': 'application/json' } });
}
