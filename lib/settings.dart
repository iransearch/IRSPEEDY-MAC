import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;

import 'catalog.dart';
import 'connection.dart';
import 'policy.dart';
import 'settings_chrome.dart';

part 'settings_methods.dart';
part 'settings_sharing.dart';

enum ShareKind { off, lan, hotspot }

String formatBytes(int count) {
  final units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = count.toDouble();
  var i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024;
    i++;
  }
  return faDigits(value.toStringAsFixed(i == 0 || value >= 100 ? 0 : 1)) + ' ' + units[i];
}

class NetworkSettings extends StatefulWidget {
  const NetworkSettings({
    super.key, required this.link, this.live = false, this.pickOnOpen = false,
    this.mode, this.onMode, this.onPassword, this.onMaintenance,
  });
  final Connection link;
  final bool live, pickOnOpen;
  final Mode? mode;
  final ValueChanged<Mode>? onMode;
  final VoidCallback? onPassword, onMaintenance;
  @override
  State<NetworkSettings> createState() => _NetworkSettingsState();
}

class _NetworkSettingsState extends State<NetworkSettings> {
  Connection get link => widget.link;
  late Mode mode = widget.mode ?? link.mode;
  late bool smart = link.preferences.smart;
  bool busy = false;
  String? notice;

  @override
  void initState() {
    super.initState();
    if (widget.live) link.addListener(_liveChanged);
    if (widget.pickOnOpen && !widget.live) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _methods(pickOnOpen: true);
      });
    }
  }

  void _liveChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (widget.live) link.removeListener(_liveChanged);
    super.dispose();
  }

  // Persist each confirmed page atomically. Cancelling a page never applies its draft.
  Future<void> _commit({
    RoutePreferences? methods, Mode? selected, List<String>? shield,
    Sharing? share, bool changeShare = false,
  }) async {
    final current = methods ?? link.preferences;
    final next = changeShare ? share : link.sharing;
    final nextMode = next?.hotspot == true && (selected ?? mode) == Mode.proxy
        ? Mode.tunnel : selected ?? mode;
    await link.configure(RoutePreferences(
      apps: current.apps, split: current.split, gaming: current.gaming,
      direct: current.direct, vpn: current.vpn, shield: shield ?? current.shield,
      smart: smart, reconnect: current.reconnect,
    ), next);
    if (!mounted) return;
    setState(() { mode = nextMode; notice = null; });
    widget.onMode?.call(nextMode);
  }

  Future<void> _save() async {
    if (busy || widget.live) return;
    setState(() { busy = true; notice = null; });
    try {
      await _commit();
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() => notice = _saveError);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _methods({bool pickOnOpen = false}) async {
    await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => _Methods(
      initial: link.preferences, mode: mode, pickOnOpen: pickOnOpen,
      hotspot: link.sharing?.hotspot == true,
      onSave: (prefs, selected) => _commit(methods: prefs, selected: selected),
    )));
  }

  Future<void> _shield() async {
    await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => _Shield(
      initial: link.preferences.shield, onSave: (choices) => _commit(shield: choices),
    )));
  }

  Future<void> _sharing() async {
    final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) =>
        _SharingPage(link: link, live: widget.live, mode: mode,
          onSave: (next) => _commit(changeShare: true, share: next))));
    if (mounted && changed == true && widget.live) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.live;
    final shareAvailable = !locked || link.phase == Phase.connected;
    return SettingsPage(
      title: 'تنظیمات سرویس', subtitle: 'شخصی‌سازی رفتار اتصال',
      action: !locked && widget.onMaintenance != null
          ? IconButton(key: const ValueKey('settings-maintenance'),
            tooltip: 'نگهداری و به‌روزرسانی', onPressed: busy ? null : widget.onMaintenance,
            icon: Icon(Icons.more_horiz, color: settingsMuted(context))) : null,
      busy: busy, onSave: locked ? null : _save,
      notice: !shareAvailable ? 'اتصال متوقف شده است.' : notice,
      child: _CardList(gap: 12, children: [
        _Option(key: const ValueKey('settings-methods'), large: true,
          icon: Icons.tune, accent: const Color(0xff2563eb),
          title: 'روش‌های اتصال', hint: 'VPN، پروکسی، DNS هوشمند و تقسیم تونل',
          onTap: locked ? null : () => _methods()),
        _Option(key: const ValueKey('settings-shield'), large: true,
          icon: Icons.verified_user_outlined, accent: const Color(0xff16a34a),
          title: 'شیلد', hint: 'محافظت در برابر تبلیغات و تهدیدهای آنلاین',
          onTap: locked ? null : _shield),
        _Option(key: const ValueKey('settings-share'), large: true,
          icon: Icons.wifi, accent: const Color(0xff0891b2),
          title: 'اشتراک‌گذاری اتصال', hint: 'تبدیل این دستگاه به نقطه اتصال VPN',
          onTap: shareAvailable && !link.shareBusy ? _sharing : null),
        _Option(key: const ValueKey('settings-ai'), large: true,
          icon: Icons.auto_awesome_outlined, accent: const Color(0xffec4899),
          title: 'هوش مصنوعی', hint: smart && link.aiLinks.isEmpty
              ? 'سرور در دسترس نیست. دسترسی به این سرویس‌ها محدود می‌شود.'
              : 'اتصال اختصاصی برای سرویس‌های هوش مصنوعی',
          value: smart, onTap: locked ? null : () => setState(() => smart = !smart)),
        _Option(key: const ValueKey('settings-password'), large: true,
          icon: Icons.key_outlined, accent: const Color(0xff64748b),
          title: 'تغییر رمز عبور', hint: 'به‌روزرسانی رمز عبور حساب کاربری',
          onTap: locked ? null : widget.onPassword),
      ]),
    );
  }
}

const _saveError = 'تنظیمات ذخیره نشد. دوباره تلاش کنید.';

class _CardList extends StatelessWidget {
  const _CardList({required this.children, this.gap = 8});

  final List<Widget> children;
  final double gap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, bounds) =>
    SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: (bounds.maxHeight - 32).clamp(0.0, double.infinity).toDouble()),
        child: Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          for (var i = 0; i < children.length; i++)
            Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : gap), child: children[i]),
        ]),
      ),
    ));
}

class _Option extends StatelessWidget {
  const _Option({super.key, required this.title, required this.hint, required this.onTap,
    this.icon, this.accent, this.value, this.large = false, this.hintColor,
    this.status, this.ltr = false, this.soft = false, this.height});

  final String title, hint;
  final String? status;
  final VoidCallback? onTap;
  final Color? accent, hintColor;
  final IconData? icon;
  final double? height;
  final bool? value;
  final bool large, ltr, soft;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tint = accent ?? Theme.of(context).colorScheme.primary;
    final radius = BorderRadius.circular(large ? 18 : 15);
    final softFill = dark ? const Color(0xff222d40) : const Color(0xfff5f7fb);
    return Semantics(toggled: value, enabled: onTap != null, button: value == null,
      child: Opacity(opacity: onTap == null ? .45 : 1, child: Container(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: soft ? null : const [BoxShadow(color: Color(0x08141b33), blurRadius: 4, offset: Offset(0, 2))],
        ),
        child: Material(
          color: soft ? softFill : Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(borderRadius: radius,
            side: soft ? BorderSide.none : BorderSide(color: dark ? const Color(0xff354156) : const Color(0xffeceef3))),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: onTap, child: Container(
            constraints: BoxConstraints(minHeight: height ?? (large ? 72 : 60)),
            padding: EdgeInsets.symmetric(horizontal: large ? 15 : 14, vertical: 7),
            child: Row(children: [
              if (icon != null) ...[
                Container(
                  width: large ? 42 : 36, height: large ? 42 : 36,
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(large ? 13 : 11),
                    color: tint.withAlpha(dark ? 46 : 26)),
                  child: Icon(icon, size: large ? 21 : 17,
                    color: dark ? Color.lerp(tint, Colors.white, .35) : tint)),
                const SizedBox(width: 11),
              ],
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min, children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                    textDirection: ltr ? TextDirection.ltr : TextDirection.rtl,
                    style: TextStyle(fontSize: large ? 14.5 : 13.5, fontWeight: FontWeight.w700, height: 1.4)),
                  Text(hint, maxLines: ltr ? 1 : 2, overflow: TextOverflow.ellipsis,
                    textDirection: ltr ? TextDirection.ltr : TextDirection.rtl,
                    style: TextStyle(fontSize: 11, color: hintColor ?? settingsMuted(context), height: 1.35)),
                ])),
              const SizedBox(width: 8),
              if (status != null) Text(status!, style: TextStyle(fontSize: 12, color: settingsMuted(context))),
              if (value != null) _Pill(value!, large: large || soft) else
                Container(width: large ? 26 : 18, height: 26,
                  decoration: large ? BoxDecoration(shape: BoxShape.circle, color: softFill) : null,
                  child: Icon(Icons.chevron_left, size: 16, textDirection: TextDirection.ltr, color: settingsMuted(context))),
            ]),
          )),
        ),
      )));
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.value, {required this.large});
  final bool value, large;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    const duration = Duration(milliseconds: 160);
    return AnimatedContainer(
      duration: duration, width: large ? 46 : 42, height: large ? 26 : 24,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: value ? const [Color(0xff22b37a), Color(0xff159a63)]
            : dark ? const [Color(0xff49566f), Color(0xff49566f)] : const [Color(0xffdee1e8), Color(0xffdee1e8)]),
      ),
      child: AnimatedAlign(duration: duration, alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(width: large ? 20 : 18, height: large ? 20 : 18,
          decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white,
            boxShadow: [BoxShadow(color: Color(0x40141b33), blurRadius: 4, offset: Offset(0, 2))]))),
    );
  }
}
