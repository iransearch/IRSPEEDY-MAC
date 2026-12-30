import 'package:flutter/material.dart';

import 'appearance.dart';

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
        child: Center(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(children: [
            WindowDragRegion(child: Container(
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
            Expanded(child: AbsorbPointer(absorbing: busy, child: child)),
            if (notice != null) Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
              child: Text(notice!, style: TextStyle(color: colors.error, fontSize: 12),
                textAlign: TextAlign.center)),
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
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
        )),
      )),
    );
  }
}

Color settingsMuted(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? const Color(0xffa9b4cb) : const Color(0xff8a8fa3);
