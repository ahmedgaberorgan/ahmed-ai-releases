import 'dart:math';

/// تقدير تقريبي من ميل الموبايل ومكان أسفل الحاجة في الصورة، مش قياس.
/// الأرقام دي محتاجة معايرة على موبايلك (SETUP_DEPTH.md)
const cameraHeight = 1.3; // متر من الأرض للكاميرا وهي على الصدر

// زاوية الرؤية: البث 3:4 (ResolutionPreset.medium/high)، والموديل بياخد الفريم كله
// ويتكبس لمربع، فالمحور الطويل (بالطول) زاويته 65 والمحور القصير (بالعرض) 51.
// الرقمين دول محسوبين من نسبة 3:4 على أساس 65 للطويل، مش مقاسين بالمسطرة على الجهاز.
// عمداً بنستخدم أرقام أكبر شوية: الزاوية الأكبر بتطلّع المسافة أقصر من الحقيقة،
// وإحنا عايزين نغلط ناحية "قريب" مش ناحية "بعيد".
const fovLong = 67.0; // المحور الطويل
const fovShort = 53.0; // المحور القصير
const verticalFov = fovLong;
const stepLength = 0.65;

/// ميل الكاميرا لتحت بالدرجات من الجاذبية، مهما الموبايل ملفوف في الإيد
double pitchDown(double x, double y, double z) {
  if (!x.isFinite || !y.isFinite || !z.isFinite) return 0;
  final xy = sqrt(x * x + y * y);
  return atan2(z, xy) * 180 / pi;
}

/// الموبايل ملفوف أنهي ربع: 0 بالطول، 90 أو 270 بالعرض، 180 مقلوب.
/// last بيفضل لو الميل بين وضعين أو الموبايل نايم
int holdTurn(double x, double y, int last) {
  if (!x.isFinite || !y.isFinite) return last;
  if (x.abs() < 4 && y.abs() < 4) return last;
  if (x.abs() > y.abs() * 1.3) return x > 0 ? 90 : 270;
  if (y.abs() > x.abs() * 1.3) return y > 0 ? 0 : 180;
  return last;
}

/// بالعرض المحور الطويل بيبقى أفقي، فالرأسي بياخد زاوية المحور القصير
double fovFor(int turn) => (turn == 90 || turn == 270) ? fovShort : fovLong;

/// صف الأفق في خريطة 256. فوقه مفيش أرض
int horizonRow(double pitch, double fov) {
  if (!pitch.isFinite || !fov.isFinite || fov <= 1 || fov >= 179) return 128;
  final tanHalfFov = tan(fov * pi / 360);
  if (tanHalfFov == 0) return 128;
  final row = 128 - 128 * tan(pitch.clamp(-85.0, 85.0) * pi / 180) / tanHalfFov;
  return row.isFinite ? row.round() : 128;
}

/// المسافة على أرض مستوية للنقطة اللي ارتفاعها في الصورة bottom (صفر فوق، واحد تحت)
double? meters(double bottom, double pitch, [double fov = verticalFov]) {
  if (!bottom.isFinite || !pitch.isFinite || !fov.isFinite || fov <= 1 || fov >= 179) return null;
  final clampedBottom = bottom.clamp(0.0, 1.0);
  final below = pitch * pi / 180 + atan((clampedBottom - 0.5) * 2 * tan(fov * pi / 360));
  if (!below.isFinite || below < 5 * pi / 180 || below >= pi / 2) return null; // قرب الأفق الخطأ كبير جداً
  final d = cameraHeight / tan(below);
  return d.isFinite && d > 0 ? d : null;
}

String stepsText(double m) {
  if (!m.isFinite || m <= 0) return 'قريب جداً';
  final n = max(1, (m / stepLength).round());
  if (n == 1) return 'خطوة';
  if (n == 2) return 'خطوتين';
  if (n <= 10) return '$n خطوات';
  return '$n خطوة'; // 11 وطالع: المفرد
}
