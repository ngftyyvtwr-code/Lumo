import 'package:material_ui/material_ui.dart';

ThemeData buildAppTheme(Brightness brightness) {
  final light = brightness == Brightness.light;
  final primary = light ? Colors.black : Colors.white;
  final onPrimary = light ? Colors.white : Colors.black;
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF808080),
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
  ).copyWith(
    primary: primary,
    onPrimary: onPrimary,
    secondary: light ? const Color(0xFF454545) : const Color(0xFFBDBDBD),
    onSecondary: light ? Colors.white : Colors.black,
    tertiary: light ? const Color(0xFF666666) : const Color(0xFFE0E0E0),
    onTertiary: light ? Colors.white : Colors.black,
    error: light ? const Color(0xFF333333) : const Color(0xFFCCCCCC),
    onError: light ? Colors.white : Colors.black,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: light ? Colors.white : Colors.black,
    splashFactory: InkSparkle.splashFactory,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        color: light ? Colors.black : Colors.white,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: light ? const Color(0xFFF7F7F7) : const Color(0xFF111111),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      margin: EdgeInsets.zero,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor:
          light ? const Color(0xFF222222) : const Color(0xFFEAEAEA),
      contentTextStyle: TextStyle(color: light ? Colors.white : Colors.black),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: light ? const Color(0xFFD8D8D8) : const Color(0xFF333333),
      thickness: 0.6,
      space: 1,
    ),
  );
}

class AppBackground extends StatelessWidget {
  final Widget child;
  const AppBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: child,
      );
}
