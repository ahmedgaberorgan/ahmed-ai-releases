import 'package:flutter/material.dart';

const bg = Color(0xFF0E0B1F);
const surface = Color(0xFF1A1633);
const surfaceElevated = Color(0xFF231E42);
const violet = Color(0xFF8B5CF6);
const cyan = Color(0xFF22D3EE);
const gradient = LinearGradient(colors: [violet, cyan], begin: Alignment.topRight, end: Alignment.bottomLeft);

final appTheme = ThemeData(
  useMaterial3: true,
  brightness: Brightness.dark,
  colorScheme: ColorScheme.fromSeed(
    seedColor: violet,
    brightness: Brightness.dark,
    surface: bg,
    secondary: cyan,
  ),
  scaffoldBackgroundColor: bg,
  appBarTheme: const AppBarTheme(
    backgroundColor: bg,
    surfaceTintColor: Colors.transparent,
    centerTitle: false,
    elevation: 0,
  ),
  cardTheme: CardThemeData(
    color: surface,
    elevation: 0,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: Colors.white10),
    ),
  ),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: surface,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: const BorderSide(color: Colors.white12),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: const BorderSide(color: Colors.white12),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: const BorderSide(color: cyan, width: 1.5),
    ),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    ),
  ),
  snackBarTheme: SnackBarThemeData(
    behavior: SnackBarBehavior.floating,
    backgroundColor: surfaceElevated,
    contentTextStyle: const TextStyle(color: Colors.white),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  ),
  navigationBarTheme: const NavigationBarThemeData(
    backgroundColor: surface,
    indicatorColor: Color(0x338B5CF6),
    surfaceTintColor: Colors.transparent,
  ),
  bottomSheetTheme: const BottomSheetThemeData(
    backgroundColor: surface,
    surfaceTintColor: Colors.transparent,
  ),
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
