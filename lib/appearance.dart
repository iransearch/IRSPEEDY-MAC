import 'package:flutter/material.dart';

import 'connection.dart';

final appearance = ValueNotifier<ThemeMode>(ThemeMode.system);

class AppearanceMenu extends StatelessWidget {
  const AppearanceMenu({super.key});
  @override
  Widget build(BuildContext context) => PopupMenuButton<ThemeMode>(
    tooltip: 'ظاهر برنامه',
    initialValue: appearance.value,
    icon: const Icon(Icons.contrast_rounded, size: 20),
    onSelected: (mode) async {
      appearance.value = mode;
      try { await control.invokeMethod<bool>('appearance', mode.name); } catch (_) {}
    },
    itemBuilder: (_) => [
      for (final (mode, title) in const [
        (ThemeMode.system, 'هماهنگ با مک'), (ThemeMode.light, 'روشن'), (ThemeMode.dark, 'تیره')
      ]) CheckedPopupMenuItem(value: mode, checked: appearance.value == mode, child: Text(title)),
    ],
  );
}

ThemeData desktopTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xff1366d6), brightness: brightness).copyWith(
    primary: dark ? const Color(0xff97c6ff) : const Color(0xff125cce),
    surface: dark ? const Color(0xff19202c) : Colors.white,
    onSurface: dark ? const Color(0xffe6eefb) : const Color(0xff172841),
    outlineVariant: dark ? const Color(0xff374252) : const Color(0xffdbe3ee),
  );
  final radius = BorderRadius.circular(10);
  return ThemeData(
    colorScheme: scheme,
    fontFamily: 'Vazirmatn', brightness: brightness,
    scaffoldBackgroundColor: dark ? const Color(0xff121924) : const Color(0xfff5f8fc),
    visualDensity: VisualDensity.compact,
    splashFactory: NoSplash.splashFactory,
    dividerColor: scheme.outlineVariant,
    appBarTheme: AppBarTheme(backgroundColor: scheme.surface, surfaceTintColor: Colors.transparent,
        centerTitle: true, titleTextStyle: TextStyle(color: scheme.onSurface,
            fontFamily: 'Vazirmatn', fontSize: 16, fontWeight: FontWeight.w700)),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 450)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: scheme.surface, isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      border: OutlineInputBorder(borderRadius: radius),
      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: scheme.outlineVariant), borderRadius: radius),
      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: scheme.primary, width: 1.6), borderRadius: radius),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
      minimumSize: const Size(88, 52),
      shape: RoundedRectangleBorder(borderRadius: radius),
      textStyle: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 15, fontWeight: FontWeight.w700),
    )),
  );
}
