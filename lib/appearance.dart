import 'package:flutter/material.dart';

import 'connection.dart';

final appearance = ValueNotifier<ThemeMode>(ThemeMode.system);

Future<void> _setAppearance(ThemeMode mode) async {
  appearance.value = mode;
  try { await control.invokeMethod<bool>('appearance', mode.name); } catch (_) {}
}

const _themes = [
  (ThemeMode.system, 'هماهنگ با مک'), (ThemeMode.light, 'روشن'), (ThemeMode.dark, 'تیره'),
];

List<PopupMenuEntry<ThemeMode>> _appearanceOptions() => [
  for (final (mode, title) in _themes)
    CheckedPopupMenuItem(value: mode, checked: appearance.value == mode, child: Text(title)),
];

class SettingsMenu extends StatelessWidget {
  const SettingsMenu({super.key, this.onMaintenance, this.onRenew});
  final VoidCallback? onMaintenance, onRenew;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final menuStyle = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(colors.surface),
      elevation: const WidgetStatePropertyAll(0),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 4, horizontal: 3)),
      side: WidgetStatePropertyAll(BorderSide(color: colors.outlineVariant)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
    );
    return MenuAnchor(
      style: menuStyle,
      builder: (_, menu, child) => IconButton(
        key: const ValueKey('settings-more'), tooltip: 'گزینه‌های بیشتر',
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        icon: const Icon(Icons.more_horiz)),
      menuChildren: [
        if (onMaintenance != null)
          MenuItemButton(key: const ValueKey('settings-maintenance'), onPressed: onMaintenance,
            child: const Text('نگهداری و به‌روزرسانی')),
        if (onRenew != null) MenuItemButton(onPressed: onRenew, child: const Text('تمدید اشتراک')),
        SubmenuButton(menuStyle: menuStyle, menuChildren: [
          for (final (mode, title) in _themes)
            MenuItemButton(onPressed: () => _setAppearance(mode),
              leadingIcon: Icon(appearance.value == mode ? Icons.check : null, size: 16),
              child: Text(title)),
        ], child: const Text('ظاهر برنامه')),
      ]);
  }
}

class _AppearanceToggle extends StatelessWidget {
  const _AppearanceToggle();

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Secondary click also restores following the Mac's system appearance.
    Future<void> choose(Offset at) async {
      final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
      final mode = await showMenu<ThemeMode>(
        context: context,
        position: RelativeRect.fromSize(overlay.globalToLocal(at) & Size.zero, overlay.size),
        items: _appearanceOptions(),
      );
      if (mode != null && context.mounted) await _setAppearance(mode);
    }
    return GestureDetector(
      onSecondaryTapDown: (details) => choose(details.globalPosition),
      onLongPressStart: (details) => choose(details.globalPosition),
      child: IconButton(
        key: const ValueKey('appearance'),
        tooltip: dark ? 'فعال کردن تم روشن' : 'فعال کردن تم تاریک',
        icon: Icon(dark ? Icons.dark_mode_outlined : Icons.light_mode_outlined, size: 19),
        onPressed: () => _setAppearance(dark ? ThemeMode.light : ThemeMode.dark),
      ),
    );
  }
}

Future<void> _windowAction(String method) async {
  try { await control.invokeMethod<void>(method); } catch (_) {}
}

class WindowDragRegion extends StatelessWidget {
  const WindowDragRegion({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    onPanStart: (_) => _windowAction('dragWindow'),
    child: child,
  );
}

class WindowHeader extends StatelessWidget {
  const WindowHeader({super.key, this.actions = const [], this.settings,
    this.login = false, this.showVersion = true});
  final List<Widget> actions;
  final Widget? settings;
  final bool login, showVersion;

  @override
  Widget build(BuildContext context) {
    const version = String.fromEnvironment('APP_VERSION');
    final scheme = Theme.of(context).colorScheme;
    final iconColor = scheme.brightness == Brightness.dark ? const Color(0xffafbcd6) : const Color(0xff5b6478);
    final brand = Row(mainAxisSize: MainAxisSize.min, children: [
      Text('IRSPEEDY', style: TextStyle(color: scheme.onSurface, fontSize: 15, fontWeight: FontWeight.w700)),
      if (!login && showVersion && version.isNotEmpty)
        Padding(padding: const EdgeInsets.only(left: 8, top: 3),
          child: Text('v$version', style: TextStyle(color: scheme.outline, fontSize: 11, fontWeight: FontWeight.w500))),
    ]);
    return WindowDragRegion(child: Directionality(
      textDirection: TextDirection.ltr,
      child: IconButtonTheme(
        data: IconButtonThemeData(style: IconButton.styleFrom(
          foregroundColor: iconColor, minimumSize: Size.zero, padding: EdgeInsets.zero,
          fixedSize: const Size.square(30), tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        )),
        child: SizedBox(height: 56, child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            SizedBox(width: 125, child: Row(children: [
              Image.asset('branding/AppIcon.png', width: 24, height: 32, excludeFromSemantics: true),
              if (login) const Padding(padding: EdgeInsets.only(left: 10), child: _AppearanceToggle()),
              for (final action in actions) Padding(padding: const EdgeInsets.only(left: 10), child: action),
            ])),
            Expanded(child: Center(child: FittedBox(fit: BoxFit.scaleDown,
              child: brand))),
            SizedBox(width: 125, child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (settings != null) ...[
                settings!,
                VerticalDivider(width: 21, thickness: 1, indent: 19, endIndent: 19, color: scheme.outlineVariant),
              ],
              IconButton(key: const ValueKey('minimizeWindow'), tooltip: 'کوچک کردن',
                icon: const Icon(Icons.remove, size: 17), onPressed: () => _windowAction('minimizeWindow')),
              const SizedBox(width: 10),
              IconButton(key: const ValueKey('closeWindow'), tooltip: 'بستن پنجره',
                icon: const Icon(Icons.close, size: 17), onPressed: () => _windowAction('closeWindow')),
            ])),
          ]),
        )),
      ),
    ));
  }
}

class WindowBackground extends StatelessWidget {
  const WindowBackground({super.key, required this.child, this.gradient});
  final Widget child;
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(gradient: gradient ?? LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: Theme.of(context).brightness == Brightness.dark
        ? const [Color(0xff181f2b), Color(0xff141a26)]
        : const [Colors.white, Color(0xfff8fafc)],
    )),
    child: child,
  );
}

class WindowsActionButton extends StatelessWidget {
  const WindowsActionButton({super.key, required this.label, required this.onPressed, this.height = 52});
  final String label;
  final VoidCallback? onPressed;
  final double height;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(14);
    return Container(
      width: double.infinity, height: height,
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: dark ? const [Color(0xff3459b5), Color(0xff294797)]
              : const [Color(0xff2447a8), Color(0xff1e3a8a)]),
        boxShadow: onPressed == null ? null : const [
          BoxShadow(color: Color(0x4d1e3a8a), offset: Offset(0, 10), blurRadius: 22, spreadRadius: -6),
        ],
      ),
      child: FilledButton(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: radius),
          minimumSize: Size.zero, backgroundColor: Colors.transparent,
          foregroundColor: Colors.white, disabledBackgroundColor: const Color(0xff7b849c),
          disabledForegroundColor: Colors.white, shadowColor: Colors.transparent,
        ),
        onPressed: onPressed,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          const SizedBox(width: 12),
          const Icon(Icons.arrow_back_rounded, size: 17, textDirection: TextDirection.ltr),
        ]),
      ),
    );
  }
}

ThemeData desktopTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xff1e3a8a), brightness: brightness).copyWith(
    primary: dark ? const Color(0xffa9bdf6) : const Color(0xff1e3a8a),
    surface: dark ? const Color(0xff1c2535) : Colors.white,
    onSurface: dark ? const Color(0xfff1f5ff) : const Color(0xff141b33),
    onSurfaceVariant: dark ? const Color(0xffb0bcd1) : const Color(0xff6b7280),
    outline: dark ? const Color(0xffa9b4cb) : const Color(0xff9ca3b4),
    outlineVariant: dark ? const Color(0xff343e50) : const Color(0xffe1e4ec),
    primaryContainer: dark ? const Color(0xff26324b) : const Color(0xffeff5ff),
    onPrimaryContainer: dark ? const Color(0xffcad8ff) : const Color(0xff142057),
  );
  final radius = BorderRadius.circular(12);
  return ThemeData(
    colorScheme: scheme,
    fontFamily: 'Vazirmatn', brightness: brightness,
    scaffoldBackgroundColor: dark ? const Color(0xff181f2b) : const Color(0xfffafbfd),
    visualDensity: VisualDensity.compact,
    splashFactory: NoSplash.splashFactory,
    dividerColor: scheme.outlineVariant,
    appBarTheme: AppBarTheme(backgroundColor: scheme.surface, surfaceTintColor: Colors.transparent,
        centerTitle: true, titleTextStyle: TextStyle(color: scheme.onSurface,
            fontFamily: 'Vazirmatn', fontSize: 16, fontWeight: FontWeight.w700)),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 400)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: scheme.surface, isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(borderRadius: radius),
      enabledBorder: OutlineInputBorder(borderSide: BorderSide(
        color: dark ? const Color(0xff3a465e) : scheme.outlineVariant), borderRadius: radius),
      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: scheme.primary), borderRadius: radius),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
      minimumSize: const Size(88, 52),
      shape: RoundedRectangleBorder(borderRadius: radius),
      textStyle: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 15, fontWeight: FontWeight.w700),
    )),
  );
}
