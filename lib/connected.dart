import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'account.dart';
import 'catalog.dart';
import 'connection.dart';
import 'country_info.dart';
import 'flags.dart';

String accountValidity(AccountSession account) {
  final left = account.remaining;
  if (left == null) return 'از اولین اتصال';
  if (left <= Duration.zero) return 'منقضی شده';
  if (left.inDays > 0) return '${faDigits(left.inDays)} روز';
  if (left.inHours > 0) return '${faDigits(left.inHours)} ساعت';
  if (left.inMinutes > 0) return '${faDigits(left.inMinutes)} دقیقه';
  return 'کمتر از یک دقیقه';
}

const _green = Color(0xff17a366);
const _mint = Color(0xff42d697);

/// Dashboard owns the connection, its notifications and the one-second clock.
class ConnectedView extends StatelessWidget {
  const ConnectedView({
    super.key, required this.link, required this.account, required this.notice,
    required this.busy, required this.onTimeZone, required this.onServices,
    required this.onSharing, required this.onUsage,
  });

  final Connection link;
  final AccountSession account;
  final String? notice;
  final bool busy;
  final VoidCallback onTimeZone, onServices, onSharing, onUsage;

  Widget _connecting(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final stopping = link.phase == Phase.stopping;
    final message = switch (link.phase) {
      Phase.reconnecting => link.online ? 'در حال اتصال دوباره…' : 'در انتظار اینترنت',
      Phase.stopping => 'در حال قطع اتصال…',
      _ => 'در حال اتصال…',
    };
    return Center(child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      const _Orbit(connected: false),
      const SizedBox(height: 35),
      Semantics(liveRegion: true, child: Text(message,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
      const SizedBox(height: 8),
      Text(link.message ?? notice ?? (stopping || !link.online ? '' : 'در حال برقراری یک ارتباط امن'),
          textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
      const SizedBox(height: 18),
      SizedBox(width: 200, child: LinearProgressIndicator(
        value: MediaQuery.disableAnimationsOf(context) ? 0 : null,
        minHeight: 5, borderRadius: BorderRadius.circular(3))),
      const SizedBox(height: 8),
      TextButton(onPressed: stopping || busy ? null : link.stop,
        child: const Text('لغو اتصال', style: TextStyle(fontSize: 11))),
    ])));
  }

  Widget _tools(BuildContext context) => MenuAnchor(
    menuChildren: [
      MenuItemButton(onPressed: link.shareBusy || busy ? null : onSharing,
        leadingIcon: const Icon(Icons.wifi_tethering_rounded, size: 17),
        child: Text(link.sharing == null ? 'اشتراک‌گذاری اتصال' : 'جزئیات اشتراک')),
      MenuItemButton(onPressed: onServices,
        leadingIcon: const Icon(Icons.fact_check_outlined, size: 17),
        child: const Text('بررسی دسترسی')),
      MenuItemButton(onPressed: onUsage,
        leadingIcon: const Icon(Icons.bar_chart_rounded, size: 17),
        child: const Text('آمار مصرف برنامه‌ها')),
    ],
    builder: (_, controller, child) => Tooltip(message: 'ابزارهای اتصال', child: InkWell(
      key: const ValueKey('connection-tools'),
      customBorder: const CircleBorder(),
      onTap: () => controller.isOpen ? controller.close() : controller.open(),
      onSecondaryTapDown: (details) => controller.open(position: details.localPosition),
      child: child,
    )),
    child: Semantics(label: 'متصل', child: _Orbit(connected: true, testing: link.exit.testing)),
  );

  Widget _server(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final pool = link.active;
    final code = pool == null ? '' : poolCode(pool);
    final ms = pool == null ? null : link.catalog.latency(pool);
    final mode = link.mode == Mode.proxy ? 'پروکسی سیستم' : link.mode == Mode.perApp ? 'برنامه‌ها'
        : link.preferences.gaming ? 'بازی' : link.preferences.split ? 'برنامه‌های انتخابی' : 'اتصال کامل';
    final subtitle = [if (ms != null) '${faDigits(ms)} میلی‌ثانیه',
      if (link.automatic) 'موقعیت هوشمند', mode].join(' · ');
    final zone = link.exit.zone;
    final tzLabel = link.zoneChanged ? 'بازگرداندن ساعت مک'
        : zone == null ? 'منطقهٔ زمانی در دسترس نیست' : 'هماهنگی ساعت با $zone';
    final facts = !link.automatic && code == 'DE' ? countryInfo(code) : null;
    final secondary = dark ? const Color(0xffafbdd9) : const Color(0xff5b6ba8);
    return Container(
      constraints: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: dark ? const [Color(0xff26324b), Color(0xff222d44)]
              : const [Color(0xffeff5ff), Color(0xffe6f0fe)]),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: dark ? const Color(0xff46597e) : const Color(0xffc9dbfb))),
      child: Row(children: [
        if (code.isNotEmpty) CountryFlag(code) else Icon(Icons.public, size: 30, color: secondary),
        const SizedBox(width: 10),
        Expanded(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(pool == null ? 'موقعیت هوشمند' : poolLabel(pool),
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold,
                color: dark ? const Color(0xffcad8ff) : const Color(0xff142057))),
            Tooltip(message: subtitle, child: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: secondary, fontWeight: FontWeight.w500))),
          ])),
        if (facts != null) Tooltip(message: facts.label, child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 100),
          child: Text(facts.label.split(' (').first.replaceFirst('   ·   ', '\n'),
            style: TextStyle(fontSize: 10.5, color: secondary), maxLines: 2, overflow: TextOverflow.ellipsis))),
        const SizedBox(width: 10),
        IconButton(
          tooltip: tzLabel, icon: Icon(link.zoneChanged ? Icons.restore : Icons.schedule, size: 17),
          onPressed: link.zoneBusy || (!link.zoneChanged && zone == null) ? null : onTimeZone,
          style: IconButton.styleFrom(fixedSize: const Size.square(32),
            minimumSize: const Size.square(32), padding: EdgeInsets.zero,
            foregroundColor: colors.primary, backgroundColor: colors.primary.withValues(alpha: .08),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9))),
        ),
      ]),
    );
  }

  Widget _account(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final elapsed = link.uptime.elapsed;
    final time = [elapsed.inHours, elapsed.inMinutes % 60, elapsed.inSeconds % 60]
        .map((n) => n.toString().padLeft(2, '0')).join(':');
    final expires = account.expiresAt;
    final credit = account.expired ? colors.error : dark ? _mint : _green;
    Widget metric(String title, IconData icon, String value, [Color? color]) =>
      ConstrainedBox(constraints: const BoxConstraints(minHeight: 34), child: Row(children: [
        Icon(icon, size: 14, color: color ?? colors.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(child: Text(title, style: TextStyle(fontSize: 12,
          fontWeight: FontWeight.bold, color: colors.onSurfaceVariant))),
        Flexible(child: Text(value, textDirection: color == null ? TextDirection.ltr : TextDirection.rtl,
          maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(
            fontSize: 12.5, fontWeight: FontWeight.bold, color: color))),
      ]));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(color: colors.surface, borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant)),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        metric('مدت زمان اتصال', Icons.schedule, faDigits(time)),
        const Divider(height: 1),
        metric('تاریخ انقضا', Icons.calendar_today_outlined,
          expires == null ? '—' : jalaliTehran(expires)),
        const Divider(height: 1),
        metric('اعتبار باقی‌مانده', Icons.shield_outlined, accountValidity(account), credit),
      ]),
    );
  }

  Widget _address(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ip = link.exit.ip ?? (link.exit.locating || !link.exit.requested ? 'در حال دریافت…' : 'نامشخص');
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      Text('آی‌پی دریافتی کاربر', style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11.5)),
      const SizedBox(width: 6),
      Flexible(child: SelectableText(ip, textDirection: TextDirection.ltr,
          style: TextStyle(fontSize: 11.5, color: colors.onSurfaceVariant, fontWeight: FontWeight.bold))),
      IconButton(tooltip: 'دریافت دوباره', onPressed: link.exit.locating ? null : link.locate,
        constraints: const BoxConstraints.tightFor(width: 30, height: 30), padding: EdgeInsets.zero,
        icon: const Icon(Icons.refresh_rounded, size: 15)),
    ]);
  }

  Widget _disconnect() => Container(
    height: 46, margin: const EdgeInsets.fromLTRB(22, 8, 22, 18),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(14),
      gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [Color(0xffdc2626), Color(0xffb91c1c)]),
      boxShadow: const [BoxShadow(color: Color(0x51b91c1c), offset: Offset(0, 5), blurRadius: 14)],
    ),
    child: FilledButton(
      style: FilledButton.styleFrom(backgroundColor: Colors.transparent, foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
      onPressed: busy ? null : link.stop,
      child: const Row(mainAxisAlignment: MainAxisAlignment.center, textDirection: TextDirection.ltr,
        children: [Icon(Icons.power_settings_new_rounded, size: 16), SizedBox(width: 10), Text('قطع اتصال')]),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (link.phase != Phase.connected) return _connecting(context);
    final colors = Theme.of(context).colorScheme;
    final message = link.message ?? notice;
    final usage = link.active?.residential == true ? account.usage : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: Stack(alignment: Alignment.centerLeft, children: [
        Positioned.fill(child: LayoutBuilder(builder: (_, size) {
          final space = size.maxHeight - 224 - (message == null ? 0 : 42) - (usage == null ? 0 : 24);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 6, 22, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Center(child: SizedBox.square(dimension: space.clamp(180, 336).toDouble(),
                child: FittedBox(child: _tools(context)))),
              const SizedBox(height: 8),
              _server(context),
              const SizedBox(height: 16),
              _account(context),
              _address(context),
              if (usage != null) Text(usage.label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
              if (message != null) Semantics(liveRegion: true, child: Text(message,
                textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: colors.error))),
            ]),
          );
        })),
        Tooltip(message: 'آمار مصرف برنامه‌ها', child: Material(
          color: colors.primary.withValues(alpha: .08),
          shape: RoundedRectangleBorder(side: BorderSide(color: colors.outlineVariant),
            borderRadius: const BorderRadius.horizontal(right: Radius.circular(11))),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: onUsage, child: SizedBox(width: 26, height: 60,
            child: Icon(Icons.arrow_left, size: 18, color: colors.primary, textDirection: TextDirection.ltr))),
        )),
      ])),
      _disconnect(),
    ]);
  }
}

class _Orbit extends StatefulWidget {
  const _Orbit({required this.connected, this.testing = false});
  final bool connected, testing;
  @override
  State<_Orbit> createState() => _OrbitState();
}

class _OrbitState extends State<_Orbit> with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.stop();
    } else if (!_motion.isAnimating) {
      _motion.repeat();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  Widget _rocket() {
    const folder = 'branding/RocketLayers';
    return SizedBox(width: 136, height: 183, child: Stack(fit: StackFit.expand, children: [
      Image.asset('$folder/01-shield-heart-background.png', excludeFromSemantics: true),
      const Align(alignment: Alignment(0, .19), child: DecoratedBox(
        decoration: BoxDecoration(gradient: RadialGradient(colors: [Color(0xaeffd678), Color(0x00f97316)])),
        child: SizedBox.square(dimension: 30))),
      Image.asset('$folder/02-exhaust-flame-shape.png', excludeFromSemantics: true),
      AnimatedBuilder(animation: _motion, builder: (_, child) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (bounds) {
          final offset = -2.6 * bounds.height * ((_motion.value * 6) % 1);
          return const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
            tileMode: TileMode.repeated, stops: [0, .08, .22, .42, .58, .76, .92, 1],
            colors: [Color(0xa6fffdf0), Color(0xa6fffdf0), Color(0xa6fde68a), Color(0xa6fb923c),
                     Color(0xa6f97316), Color(0xa6fb923c), Color(0xa6fffdf0), Color(0xa6fffdf0)])
              .createShader(Rect.fromLTWH(0, offset, bounds.width, bounds.height * 2.6));
        },
        child: child,
      ), child: Image.asset('$folder/02-exhaust-flame-shape.png', excludeFromSemantics: true)),
      Image.asset('$folder/03-rocket-foreground.png', excludeFromSemantics: true),
    ]));
  }

  @override
  Widget build(BuildContext context) {
    final connected = widget.connected;
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final tone = connected ? (dark ? _mint : _green) : colors.primary;
    final size = connected ? 336.0 : 300.0;
    return RepaintBoundary(child: SizedBox.square(dimension: size, child: Stack(
      alignment: Alignment.center, children: [
        if (connected) DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle,
            gradient: RadialGradient(colors: [tone.withValues(alpha: .16), tone.withValues(alpha: 0)])),
          child: SizedBox.square(dimension: size)),
        AnimatedBuilder(animation: _motion, builder: (_, child) {
          final pulse = (1 - math.cos(_motion.value * 2 * math.pi)) / 2;
          return Container(width: connected ? 284 + pulse * 10 : 300,
            height: connected ? 284 + pulse * 10 : 300,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(
              color: connected ? tone.withValues(alpha: .14 + pulse * .1) : colors.outlineVariant,
              width: connected ? 2 : 1)));
        }),
        if (!connected) ...[
          Container(width: 258, height: 258, decoration: BoxDecoration(
            shape: BoxShape.circle, border: Border.all(color: colors.outlineVariant))),
          RotationTransition(turns: _motion, child: Align(alignment: Alignment.topCenter,
            child: Container(width: 10, height: 10, decoration: BoxDecoration(color: tone, shape: BoxShape.circle)))),
        ],
        Container(width: connected ? 248 : 218, height: connected ? 248 : 218,
          decoration: BoxDecoration(shape: BoxShape.circle,
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: connected
              ? (dark ? const [Color(0xff181f2b), Color(0xff192e2b)]
                  : const [Colors.white, Color(0xfff3fbf7)])
              : (dark ? const [Color(0xff202c40), Color(0xff202c40)]
                  : const [Color(0xfff6f8fe), Color(0xfff6f8fe)])),
            border: Border.all(width: connected ? 1 : 2, color: tone.withValues(alpha: .18)),
            boxShadow: [BoxShadow(color: tone.withValues(alpha: .2), offset: const Offset(0, 12), blurRadius: 40)])),
        if (connected) _rocket() else Image.asset('branding/AppIcon.png',
          width: 124, height: 168, excludeFromSemantics: true),
        if (widget.testing) RotationTransition(turns: _motion, child: SizedBox.square(dimension: 284,
          child: CircularProgressIndicator(value: .25, strokeWidth: 3, color: colors.primary))),
        if (connected) Positioned(bottom: 4, child: Container(width: 72, height: 72, decoration: BoxDecoration(
          color: tone, shape: BoxShape.circle, border: Border.all(color: colors.surface, width: 6)),
          child: const Icon(Icons.check_rounded, size: 30, color: Colors.white))),
      ],
    )));
  }
}
