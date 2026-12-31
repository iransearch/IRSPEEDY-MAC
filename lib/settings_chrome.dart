import 'package:flutter/material.dart';

import 'appearance.dart';
import 'connection.dart' show control;

/// One owner per Flutter window. Nested routes restore the previous height,
/// while transient menus and system dialogs leave the current height alone.
class SettingsWindow extends StatefulWidget {
  const SettingsWindow({super.key, required this.child});
  final Widget child;

  @override
  State<SettingsWindow> createState() => _SettingsWindowState();
}

class _SettingsWindowState extends State<SettingsWindow> {
  final _pages = <Object, int>{};

  void fit(Object page, int? height) {
    final previous = _pages.values.lastOrNull;
    _pages.remove(page);
    if (height != null) _pages[page] = height;
    final next = _pages.values.lastOrNull;
    if (previous != next) _resize(next ?? 0);
  }

  Future<void> _resize(int height) async {
    try {
      await control.invokeMethod<void>('settingsHeight', height);
    } catch (_) {
      // The scrolling body also works in a host without window resizing.
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Measure the full document inside the scroll view, even when the previous
/// page was much shorter. Keep the action visible if the screen is too small.
class _Fit extends StatefulWidget {
  const _Fit({required this.header, required this.body, required this.footer});
  final Widget header, body, footer;

  @override
  State<_Fit> createState() => _FitState();
}

class _FitState extends State<_Fit> {
  final header = GlobalKey(), body = GlobalKey(), footer = GlobalKey();
  _SettingsWindowState? window;
  bool pending = false;
  ModalRoute<dynamic>? route;

  void measure() {
    if (pending || window == null || route?.isCurrent == false) return;
    pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pending = false;
      if (!mounted || route?.isCurrent == false) return;
      final height = [header, body, footer].fold<double>(0,
          (total, key) => total + key.currentContext!.size!.height);
      window?.fit(this, height.ceil());
    });
  }

  @override
  void dispose() {
    window?.fit(this, null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    window = context.findAncestorStateOfType<_SettingsWindowState>();
    route = ModalRoute.of(context);
    measure();
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) { measure(); return false; },
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        KeyedSubtree(key: header, child: widget.header),
        Flexible(child: SingleChildScrollView(
          primary: false,
          child: SizeChangedLayoutNotifier(child: Padding(
            key: body, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: widget.body,
          )),
        )),
        SizeChangedLayoutNotifier(child: KeyedSubtree(key: footer, child: widget.footer)),
      ]),
    );
  }
}

class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(18),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) Divider(height: 1, thickness: 1, indent: 15, endIndent: 15,
              color: colors.outlineVariant.withValues(alpha: .75)),
          children[i],
        ],
      ]),
    );
  }
}

class SettingsInset extends StatelessWidget {
  const SettingsInset(this.child, {super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10), child: child,
  );
}

/// The shared settings window frame, including the draggable title area.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key, required this.title, required this.subtitle, required this.child,
    required this.onSave, this.saveLabel = 'تأیید و ذخیره', this.busy = false,
    this.notice, this.action, this.onClose,
  });

  final String title, subtitle, saveLabel;
  final String? notice;
  final Widget child;
  final Widget? action;
  final VoidCallback? onSave, onClose;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final enabled = !busy && onSave != null;
    return PopScope(
      canPop: !busy,
      child: Scaffold(body: DecoratedBox(
        decoration: BoxDecoration(gradient: LinearGradient(
          begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xff181f2b), Color(0xff141a26)]
              : const [Colors.white, Color(0xfff8fafc)],
        )),
        child: Align(alignment: Alignment.topCenter, child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: _Fit(
            header: WindowDragRegion(child: Container(
              height: 62, width: double.infinity,
              decoration: BoxDecoration(border: Border(bottom: BorderSide(
                color: dark ? const Color(0xff2d3748) : const Color(0xffeef0f4)))),
              child: Stack(fit: StackFit.expand, alignment: Alignment.center, children: [
                Padding(padding: const EdgeInsets.symmetric(horizontal: 56),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text(title, style: const TextStyle(fontSize: 16, height: 1.4, fontWeight: FontWeight.w800)),
                    Text(subtitle, style: TextStyle(fontSize: 10.5, height: 1.4, color: settingsMuted(context)),
                      textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis),
                  ])),
                Positioned(left: 16, child: DecoratedBox(
                  decoration: const BoxDecoration(shape: BoxShape.circle,
                    gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                      colors: [Color(0xffef4444), Color(0xffdc2626)]),
                    boxShadow: [BoxShadow(color: Color(0x44dc2626), blurRadius: 12, offset: Offset(0, 5))]),
                  child: SizedBox.square(dimension: 30, child: IconButton(
                    key: const ValueKey('settings-close'), tooltip: 'بستن', padding: EdgeInsets.zero,
                    icon: const Icon(Icons.close, size: 18, color: Colors.white),
                    onPressed: busy ? null : onClose ?? () => Navigator.maybePop(context),
                  )),
                )),
                if (action != null) Positioned(right: 8, child: action!),
              ]),
            )),
            body: AbsorbPointer(absorbing: busy, child: child),
            footer: Column(mainAxisSize: MainAxisSize.min, children: [
              if (notice != null) Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                child: Text(notice!, style: TextStyle(color: colors.error, fontSize: 12),
                  textAlign: TextAlign.center)),
              Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: Opacity(opacity: enabled || busy ? 1 : .45, child: DecoratedBox(
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(14),
                    gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                      colors: dark ? const [Color(0xff3459b5), Color(0xff294797)]
                          : const [Color(0xff2447a8), Color(0xff1e3a8a)]),
                    boxShadow: const [BoxShadow(color: Color(0x401e3a8a), blurRadius: 16, offset: Offset(0, 8))]),
                  child: SizedBox(height: 50, width: double.infinity, child: TextButton(
                    key: const ValueKey('settings-save'), onPressed: enabled ? onSave : null,
                    style: TextButton.styleFrom(foregroundColor: Colors.white, disabledForegroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                    child: busy ? const SizedBox.square(dimension: 20, child:
                      CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : Text(saveLabel, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                  )),
                ))),
            ]),
          ),
        )),
      )),
    );
  }
}

Color settingsMuted(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? const Color(0xffa9b4cb) : const Color(0xff8a8fa3);
