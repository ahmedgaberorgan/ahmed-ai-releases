import 'package:flutter/material.dart';

const bg = Color(0xFF0E0B1F);
const surface = Color(0xFF1A1633);
const violet = Color(0xFF8B5CF6);
const cyan = Color(0xFF22D3EE);
const gradient = LinearGradient(colors: [violet, cyan], begin: Alignment.topRight, end: Alignment.bottomLeft);

final appTheme = ThemeData(
  brightness: Brightness.dark,
  colorScheme: ColorScheme.fromSeed(seedColor: violet, brightness: Brightness.dark, surface: bg),
  scaffoldBackgroundColor: bg,
  appBarTheme: const AppBarTheme(backgroundColor: bg, surfaceTintColor: Colors.transparent),
  navigationBarTheme: const NavigationBarThemeData(backgroundColor: surface),
  bottomSheetTheme: const BottomSheetThemeData(backgroundColor: surface),
);

/// دايرة متدرجة (لوجو المساعد وزرار المكالمة)
class Orb extends StatelessWidget {
  const Orb({super.key, this.size = 32, this.icon = Icons.auto_awesome, this.glow = false, this.onTap});
  final double size;
  final IconData icon;
  final bool glow;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: gradient,
            boxShadow: glow ? [BoxShadow(color: violet.withValues(alpha: .55), blurRadius: size / 2)] : null,
          ),
          child: Icon(icon, size: size * .5, color: Colors.white),
        ),
      );
}

void toast(BuildContext context, Object message) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$message')));
