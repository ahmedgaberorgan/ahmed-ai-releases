import 'package:flutter/services.dart';

/// سرعة المشي من عدد الخطوات اللي الأكسيليروميتر حاسس بيها
class Stride {
  final _steps = <DateTime>[];
  bool _above = false;

  /// magnitude: قوة الحركة من غير الجاذبية بالمتر على الثانية تربيع
  void add(double magnitude, DateTime now) {
    final above = magnitude > 1.5;
    if (above && !_above && (_steps.isEmpty || now.difference(_steps.last).inMilliseconds > 300)) _steps.add(now);
    _above = above;
    _steps.removeWhere((t) => now.difference(t).inSeconds >= 4);
  }

  /// متر على الثانية تقريباً
  double speed(DateTime now) =>
      (_steps.where((t) => now.difference(t).inMilliseconds < 4000).length / 4 * 0.65).clamp(0.0, 2.0);
}

/// كل ما تمشي أسرع، التنبيه يبدأ من أبعد (متر)
double leadDistance(double speed) => 1.5 + 2.5 * speed;

typedef Power = ({int battery, double celsius, int thermal, bool charging});

Future<Power?> readPower() async {
  try {
    final m = await const MethodChannel('device').invokeMapMethod<String, dynamic>('status');
    if (m == null) return null;
    return (
      battery: m['battery'] as int,
      celsius: (m['temperature'] as int) / 10,
      thermal: m['thermal'] as int,
      charging: m['charging'] as bool,
    );
  } catch (_) {
    return null; // MainActivity القديم
  }
}

/// نخفف الشغل؟ فيه فرق بين حد الدخول والخروج عشان ما يفضلش يروح وييجي
bool shouldLighten(Power p, bool light) {
  final hot = p.thermal >= (light ? 2 : 3) || p.celsius >= (light ? 41 : 43);
  final low = !p.charging && p.battery <= (light ? 20 : 15);
  return hot || low;
}
