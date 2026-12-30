import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';

import 'account.dart';
import 'appearance.dart';
import 'catalog.dart';
import 'connection.dart';
import 'connected.dart';
import 'country_info.dart';
import 'flags.dart';
import 'insights.dart';
import 'maintenance.dart';
import 'settings.dart';

export 'login.dart';

const _bold = FontWeight.w700;

ColorScheme _colors(BuildContext context) => Theme.of(context).colorScheme;
Color _green(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? const Color(0xff52dfb3) : const Color(0xff04795d);

Future<bool> confirm(BuildContext context, String title, String body, String action) async {
  return await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(title, style: const TextStyle(fontWeight: _bold, fontSize: 18)),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('انصراف')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(action)),
      ],
    ),
  ) ?? false;
}

Future<bool> offerInstallation(BuildContext context) async {
  var busy = false;
  String? outcome;
  return await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => StatefulBuilder(builder: (dialog, refresh) {
      final retry = const {'blockedCopy', 'conflict'}.contains(outcome);
      final finder = retry || outcome == 'manual' || outcome == 'launchFailed';
      Future<void> proceed({bool reinstall = false}) async {
        if (busy) return;
        final showFolder = finder && !reinstall;
        refresh(() => busy = true);
        String? reply;
        try {
          if (showFolder) {
            if (await control.invokeMethod<bool>('openApplications') == true) reply = 'finder';
          } else {
            reply = await control.invokeMethod<String>('installApplication');
          }
        } catch (_) {}
        if (!dialog.mounted || ModalRoute.of(dialog)?.isCurrent != true) return;
        if (showFolder && retry) {
          // Keep the new installer open so the user can move the old copy
          // aside in Finder and then explicitly repeat all verification.
          refresh(() => busy = false);
          return;
        }
        if (reply == 'opened' || reply == 'finder') {
          Navigator.pop(dialog, reply == 'opened');
          return;
        }
        refresh(() {
          busy = false;
          outcome = showFolder ? 'finderFailed' : reply ?? 'failed';
        });
      }

      final message = switch (outcome) {
        null => 'برای اتصال کامل یا اتصال برنامه‌های انتخابی، IRSPEEDY را در Applications نصب کنید. '
            'نسخهٔ نصب‌شده باز می‌شود و ممکن است لازم باشد دوباره وارد حساب شوید.\n\n'
            'بدون نصب هم می‌توانید از پروکسی سیستم استفاده کنید.',
        'manual' => 'در Finder برنامهٔ IRSPEEDY را به پوشهٔ Applications بکشید و از همان‌جا باز کنید.',
        'blockedCopy' => 'مک نسخهٔ قبلی در Applications را تأیید نکرد. آن را در Finder از این پوشه خارج کنید و اینجا «تلاش دوباره» را بزنید.',
        'conflict' => 'در Applications فایلی با همین نام وجود دارد. آن را در Finder بررسی و به پوشهٔ دیگری منتقل کنید، سپس دوباره تلاش کنید.',
        'launchFailed' => 'نسخهٔ نصب‌شده باز نشد. فایل را با Safari از صفحهٔ رسمی IRSPEEDY دوباره بگیرید و در Applications جایگزین کنید.',
        'untrusted' => 'مک این فایل را تأیید نکرد. نسخهٔ رسمی IRSPEEDY را با Safari از گیت‌هاب دوباره دانلود کنید.',
        'finderFailed' => 'پوشهٔ Applications را در Finder باز کنید و نصب را از آنجا ادامه دهید.',
        _ => 'نصب انجام نشد. دوباره تلاش کنید.',
      };
      return PopScope<bool>(
        canPop: !busy,
        child: AlertDialog(
          scrollable: true,
          icon: const Icon(Icons.install_desktop_rounded),
          title: const Text('نصب IRSPEEDY', style: TextStyle(fontWeight: _bold, fontSize: 18)),
          content: Semantics(liveRegion: true, child: Text(message)),
          actions: [
            TextButton(onPressed: busy ? null : () => Navigator.pop(dialog, false),
                child: Text(outcome == null ? 'فعلاً نه' : 'بستن')),
            if (retry)
              TextButton(onPressed: busy ? null : () => proceed(reinstall: true), child: const Text('تلاش دوباره')),
            if (outcome != 'untrusted' && outcome != 'finderFailed')
              FilledButton(onPressed: busy ? null : () => proceed(),
                  child: Text(busy ? 'لطفاً صبر کنید…' : finder ? 'باز کردن Applications' : 'نصب و اجرا')),
          ],
        ),
      );
    }),
  ) ?? false;
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String? text;
  @override
  Widget build(BuildContext context) => text == null ? const SizedBox.shrink() : Semantics(
    liveRegion: true, child: Padding(padding: const EdgeInsets.symmetric(vertical: 5),
      child: Text(text!, style: TextStyle(color: _colors(context).error, fontSize: 12),
          maxLines: 3, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center)));
}

class Dashboard extends StatefulWidget {
  const Dashboard({
    super.key,
    required this.account,
    required this.link,
    required this.busy,
    required this.notice,
    required this.onLogout,
    required this.onRefresh,
    this.onMaintenance,
    this.onPassword,
    this.onRenew,
    this.onUsage,
  });
  final AccountSession account;
  final Connection link;
  final bool busy;
  final String? notice;
  final VoidCallback onLogout;
  final VoidCallback? onMaintenance, onPassword, onRenew;
  final Future<void> Function()? onUsage;
  final Future<void> Function() onRefresh;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  final _query = TextEditingController();
  bool _residential = false;
  bool _refreshing = false, _reserving = false, _promptingInstall = false;
  late bool _online;
  String? _selected, _lastConnected;
  int _revision = 0;
  late Mode _mode;
  late Timer _ticker;

  Connection get link => widget.link;
  ServerCatalog get catalog => link.catalog;
  bool get _working => widget.busy || _refreshing || _reserving || Maintenance.updates.installing;
  bool get _loading => _working || _promptingInstall;
  bool get _hasHome => widget.account.pools.any((p) => p.residential);
  bool get _hasRegular => widget.account.pools.any((p) => !p.residential);
  List<ServerPool> get _choices =>
      widget.account.pools.where((p) => p.residential == _residential).toList();

  @override
  void initState() {
    super.initState();
    _mode = link.mode;
    _online = link.online;
    link.addListener(_networkChanged);
    _residential = !_hasRegular;
    _scheduleCheck();
    _ticker = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_residential && timer.tick % 30 == 0) unawaited(widget.onUsage?.call());
      if (link.phase == Phase.connected || timer.tick % 60 == 0) setState(() {});
    });
  }

  @override
  void didUpdateWidget(Dashboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account || oldWidget.link != link) {
      if (!_hasRegular || !_hasHome) _residential = !_hasRegular;
      if (!_choices.any((p) => p.id == _selected)) _selected = null;
      if (!_refreshing) _scheduleCheck();
    }
  }

  void _networkChanged() {
    if (link.phase == Phase.connected && link.active != null && !link.automatic) {
      _lastConnected = link.active!.id;
    }
    if (link.online == _online) return;
    _online = link.online;
    if (_online) _scheduleCheck();
  }

  void _scheduleCheck() {
    final id = ++_revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || id != _revision || link.phase != Phase.idle ||
          widget.account.expired || _loading || !link.online) return;
      if (_residential) unawaited(widget.onUsage?.call());
      unawaited(catalog.check(_choices.where((p) => !p.quotaExhausted).toList(), link.core.test));
    });
  }

  Future<void> _refresh() async {
    if (_loading || link.phase != Phase.idle) return;
    setState(() => _refreshing = true);
    try {
      await catalog.cancel();
      if (mounted) await widget.onRefresh();
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
        _scheduleCheck();
      }
    }
  }

  Future<void> _logout() async {
    final account = widget.account;
    final yes = await confirm(context, 'خروج از حساب',
        'با خروج از حساب، اتصال شما قطع می‌شود. از حساب خارج می‌شوید؟', 'خروج');
    if (yes && mounted && widget.account.username == account.username) widget.onLogout();
  }

  @override
  void dispose() {
    link.removeListener(_networkChanged);
    _ticker.cancel();
    _query.dispose();
    super.dispose();
  }

  ServerPool? get _picked => _choices.where((p) => p.id == _selected).firstOrNull;

  Future<void> _settings({bool applications = false, bool live = false}) async {
    if (_loading || link.phase != (live ? Phase.connected : Phase.idle)) return;
    final saved = await Navigator.push<bool>(context, MaterialPageRoute(
      builder: (context) => NetworkSettings(
        link: link, live: live, pickOnOpen: applications, mode: _mode,
        onMode: (mode) { if (mounted) setState(() => _mode = mode); },
        onMaintenance: widget.onMaintenance, onPassword: widget.onPassword,
      )));
    if (saved == true && mounted && live && link.sharing != null) await showSharing(context, link);
  }

  Future<void> _connect({bool temporary = false}) async {
    if (_loading || widget.account.expired || !link.online || link.phase != Phase.idle) return;
    if (_mode != Mode.proxy && link.needsInstallation) {
      setState(() => _promptingInstall = true);
      try {
        await offerInstallation(context);
      } finally {
        if (mounted) setState(() => _promptingInstall = false);
      }
      return;
    }
    if (_residential) {
      setState(() => _reserving = true);
      try { await widget.onUsage?.call(); }
      finally { if (mounted) setState(() => _reserving = false); }
      if (!mounted || _loading || _picked == null || widget.account.expired ||
          _picked!.quotaExhausted || catalog.latency(_picked!) == null) return;
    }
    if (temporary) {
      if (_mode != Mode.proxy || !link.canTryTemporaryProxy) return;
      final allowed = await confirm(context, 'اتصال موقت',
          'فقط برای این اتصال، مک ممکن است رمز مدیر را برای تغییر تنظیمات شبکه بخواهد. ادامه می‌دهید؟',
          'اتصال موقت');
      if (!mounted || !allowed || _loading || !link.canTryTemporaryProxy ||
          _mode != Mode.proxy || link.phase != Phase.idle || widget.account.expired) return;
      link.requestTemporaryProxy();
    }
    await link.start(_choices, _picked, _mode);
  }

  Future<void> _account() => showDialog<void>(context: context, builder: (dialog) {
    final account = widget.account;
    return AlertDialog(
      title: const Text('حساب کاربری'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(account.plan, maxLines: 1, overflow: TextOverflow.ellipsis),
        Text(accountValidity(account)),
        if (account.expiresAt case final date?) Text(jalaliTehran(date)),
        if (widget.onRenew != null)
          TextButton(onPressed: widget.onRenew, child: const Text('تمدید اشتراک')),
        TextButton(onPressed: () {
          Navigator.pop(dialog);
          _usage();
        }, child: const Text('مصرف برنامه‌ها')),
        const AppearanceMenu(),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('بستن'))],
    );
  });

  Widget _toolbar() {
    final idle = link.phase == Phase.idle;
    final connected = link.phase == Phase.connected;
    return WindowHeader(
      onBrandTap: _loading || !(idle || connected) ? null : _account,
      brandTooltip: 'حساب کاربری',
      actions: [
        if (idle) ...[
          IconButton(tooltip: 'خروج از حساب', onPressed: _loading ? null : _logout,
              icon: const Icon(Icons.logout_rounded, size: 18)),
          IconButton(tooltip: 'بررسی مجدد', onPressed: _loading || !link.online ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded, size: 20)),
        ],
      ],
      settings: idle || connected ? IconButton(
        key: const ValueKey('open-settings'), tooltip: 'تنظیمات اتصال',
        onPressed: _loading ? null : () => _settings(live: connected),
        icon: Badge(isLabelVisible: Maintenance.updates.available != null,
            child: const Icon(Icons.settings_outlined, size: 19))) : null,
    );
  }

  Future<void> _usage() => showDialog<void>(context: context, builder: (dialog) =>
    AnimatedBuilder(animation: link, builder: (_, child) {
      final rows = link.apps.totals.entries.toList()..sort((a,b) =>
          (b.value.up + b.value.down).compareTo(a.value.up + a.value.down));
      final maxBytes = rows.isEmpty ? 1 : max(1, rows.first.value.up + rows.first.value.down);
      return AlertDialog(title: const Text('مصرف برنامه‌ها'),
        content: SizedBox(width: 440, height: 320, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (link.phase == Phase.connected) ...[
            Text('↓ ' + formatBytes(link.traffic.down) + '     ↑ ' + formatBytes(link.traffic.up),
              textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: _bold)),
            const Divider(),
          ],
          const Text('از آخرین پاک‌سازی روی این مک', style: TextStyle(fontSize: 12)),
          const SizedBox(height: 12),
          Expanded(child: rows.isEmpty ? const Center(child: Text('هنوز مصرفی ثبت نشده است.'))
            : ListView.builder(itemCount: rows.length, itemBuilder: (_, i) {
              final row = rows[i];
              final name = switch (row.key) {
                '__other__' => 'سایر برنامه‌ها', '__shared__' => 'دستگاه‌های مشترک', _ => row.key,
              };
              return Padding(padding: const EdgeInsets.symmetric(vertical: 9), child: Column(children: [
                Row(children: [
                  Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  Text('↓ ' + formatBytes(row.value.down) + '     ↑ ' + formatBytes(row.value.up),
                    textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12)),
                ]),
                const SizedBox(height: 6),
                LinearProgressIndicator(value: (row.value.up + row.value.down) / maxBytes),
              ]));
            })),
        ])),
        actions: [
          TextButton(onPressed: rows.isEmpty ? null : () async {
            if (await confirm(dialog, 'پاک کردن آمار', 'آمار مصرف برنامه‌ها در این مک پاک شود؟', 'پاک کردن') &&
                mounted) await link.resetUsage();
          }, child: const Text('پاک‌سازی')),
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('بستن')),
        ]);
    }));

  Future<void> _timeZone() async {
    final zone = link.exit.zone;
    if (!link.zoneChanged) {
      if (zone == null) return;
      final ok = await confirm(context, 'هماهنگی ساعت مک',
        'منطقهٔ زمانی کل مک به $zone تغییر کند؟ هنگام قطع اتصال، تنظیم قبلی بازگردانده می‌شود.', 'تغییر منطقهٔ زمانی');
      if (!ok || !mounted || link.exit.zone != zone || link.phase != Phase.connected) return;
    }
    await link.toggleZone();
  }

  Future<void> _services() async {
    if (!link.exit.testing) unawaited(link.checkServices());
    await showDialog<void>(context: context, builder: (dialog) => AnimatedBuilder(animation: link,
      builder: (_, child) => AlertDialog(
        title: const Text('بررسی دسترسی'),
        content: SizedBox(width: 320, child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (link.phase != Phase.connected) const Text('اتصال متوقف شد.')
          else ...[
            if (link.exit.testing) const LinearProgressIndicator(),
            for (final item in serviceLabels.entries) ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(item.value, textDirection: TextDirection.ltr),
              leading: switch (link.exit.checks?[item.key]) {
                true => Text('در دسترس', style: TextStyle(color: _green(context))),
                false => Text('ناموفق', style: TextStyle(color: _colors(context).error)),
                null => Text(link.exit.testing ? 'در حال بررسی' : 'بدون نتیجه'),
              },
            ),
          ],
        ])),
        actions: [
          TextButton(onPressed: link.exit.testing || link.phase != Phase.connected ? null : link.checkServices,
            child: const Text('بررسی دوباره')),
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('بستن')),
        ],
      )));
  }

  Widget _radio(bool selected) {
    final colors = _colors(context);
    return SizedBox.square(dimension: 18, child: OverflowBox(
      minWidth: 0, minHeight: 0, maxWidth: 26, maxHeight: 26,
      child: Container(width: selected ? 26 : 18, height: selected ? 26 : 18,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(shape: BoxShape.circle, color: colors.surface,
          border: Border.all(color: selected ? colors.primary.withAlpha(75) : colors.outlineVariant)),
        child: selected ? DecoratedBox(decoration: BoxDecoration(
            shape: BoxShape.circle, color: colors.primary)) : null,
      ),
    ));
  }

  Widget _smart() {
    final selected = _selected == null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(14);
    return Semantics(selected: selected, button: true, child: Material(
      key: const ValueKey('smart'), color: Colors.transparent,
      child: Ink(
        height: 82, padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: dark ? const Color(0xff46597e) : const Color(0xffc9dbfb)),
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: dark ? const [Color(0xff26324b), Color(0xff222d44)]
                         : const [Color(0xffeff5ff), Color(0xffe6f0fe)])),
        child: InkWell(onTap: _loading ? null : () => setState(() => _selected = null),
          borderRadius: radius,
          child: Row(children: [
            _radio(selected),
            const SizedBox(width: 12),
            Expanded(child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(child: Text('انتخاب هوشمند', maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14,
                        color: dark ? const Color(0xffcad8ff) : const Color(0xff142057)))),
                  const Icon(Icons.bolt_rounded, color: Color(0xfff5b301), size: 20),
                ]),
                const SizedBox(height: 3),
                Text('بهترین سرور بر اساس موقعیت شما', maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: dark ? const Color(0xffafbdd9) : const Color(0xff5b6ba8))),
              ])),
            const SizedBox(width: 12),
            Container(width: 140, height: 58,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(12),
                boxShadow: const [BoxShadow(color: Color(0x501e3a8a), blurRadius: 14, offset: Offset(0, 5))]),
              child: const CustomPaint(painter: FlagMosaic())),
          ])),
      ),
    ));
  }

  Widget _row(ServerPool pool) {
    final colors = _colors(context);
    final selected = _selected == pool.id;
    final ms = catalog.latency(pool);
    final unavailable = pool.quotaExhausted || (_residential && ms == null);
    final color = ms == null ? colors.onSurfaceVariant
        : ms < 150 ? (colors.brightness == Brightness.dark
            ? const Color(0xff49d899) : const Color(0xff17a366))
        : ms < 350 ? const Color(0xfff59e0b) : colors.error;
    final label = poolLabel(pool);
    final details = countryInfo(poolCode(pool))?.label;
    final radius = BorderRadius.circular(14);
    return Padding(key: ValueKey(pool.id), padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Semantics(selected: selected, button: true, child: DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: const [
          BoxShadow(color: Color(0x0b101828), offset: Offset(0, 4), blurRadius: 8),
        ]),
        child: Material(
          shape: RoundedRectangleBorder(borderRadius: radius,
              side: BorderSide(color: selected ? colors.primary.withAlpha(100) : colors.outlineVariant.withAlpha(125))),
          color: colors.surface, child: InkWell(borderRadius: radius,
            onTap: _loading || unavailable ? null : () => setState(() => _selected = pool.id),
            child: Container(height: _residential ? 66 : 52,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                _radio(selected),
                const SizedBox(width: 10),
                CountryFlag(poolCode(pool), size: _residential ? 34 : 30),
                const SizedBox(width: 10),
                Expanded(child: Tooltip(message: details ?? label, child: Text(label,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)))),
                if (_lastConnected == pool.id)
                  const Tooltip(message: 'آخرین اتصال', child: Icon(Icons.star_rounded,
                    color: Color(0xfff5b301), size: 16)),
                const SizedBox(width: 8),
                if (pool.quotaExhausted) Icon(Icons.lock_outline_rounded, color: colors.error, size: 16)
                else if (ms != null) Row(textDirection: TextDirection.ltr, children: [
                  DecoratedBox(decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                    child: const SizedBox.square(dimension: 6)),
                  const SizedBox(width: 6),
                  Text('$ms ms', textDirection: TextDirection.ltr, style: TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 12.5, color: color)),
                ])
                else if (catalog.failed(pool))
                  Text('ناموفق', style: TextStyle(color: colors.error, fontSize: 12))
                else Text(catalog.busy ? '…' : '—'),
              ])),
          ),
        ),
      )));
  }

  Widget _tab(bool residential) {
    final selected = residential == _residential;
    final enabled = residential ? _hasHome : _hasRegular;
    final label = residential ? 'RESIDENTIAL' : 'VPN';
    final color = selected ? Colors.white : const Color(0xffa3adc7);
    return Expanded(child: Opacity(opacity: enabled ? 1 : .45, child: Semantics(
      selected: selected, button: true, enabled: enabled,
      child: Material(color: selected ? const Color(0xff3a5bc0) : const Color(0xff1c2331),
        borderRadius: BorderRadius.circular(8), child: InkWell(
          onTap: _loading || selected || !enabled ? null : () {
            setState(() {
              _residential = residential;
              _selected = null;
              _query.clear();
            });
            _scheduleCheck();
          },
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(height: 36, child: Row(mainAxisAlignment: MainAxisAlignment.center,
            textDirection: TextDirection.ltr, children: [
              Icon(residential ? Icons.home_outlined : Icons.shield_outlined, color: color, size: 18),
              const SizedBox(width: 7),
              Text(label, style: TextStyle(color: color, fontSize: 14,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500)),
            ])),
        )),
    )));
  }

  Widget _locations() {
    final colors = _colors(context);
    final query = faDigits(_query.text.trim().toLowerCase());
    final visible = catalog.ordered(_choices).where((p) =>
        faDigits([poolLabel(p), p.country, p.title].join(' ').toLowerCase()).contains(query)).toList();
    final usage = widget.account.usage;
    final picked = _picked;
    final disabled = _loading || !link.online || widget.account.expired || _choices.isEmpty ||
        (_residential && (picked == null || picked.quotaExhausted || catalog.latency(picked) == null));
    final install = _mode != Mode.proxy && link.needsInstallation;
    return Padding(padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(height: 46, child: TextField(controller: _query, onChanged: (_) => setState(() {}),
          style: const TextStyle(fontSize: 14), textAlignVertical: TextAlignVertical.center,
          decoration: InputDecoration(hintText: 'جستجوی سرورها', isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            suffixIcon: query.isEmpty ? null : IconButton(tooltip: 'پاک کردن جستجو',
              onPressed: () => setState(_query.clear), icon: const Icon(Icons.close, size: 16))))),
        const SizedBox(height: 10),
        Row(textDirection: TextDirection.ltr, children: [
          _tab(false), const SizedBox(width: 6), _tab(true),
        ]),
        if (_residential && usage != null) ...[
          const SizedBox(height: 8),
          Text(usage.exhausted ? 'حجم آی‌پی خانگی تمام شده است.' : usage.label,
            style: TextStyle(color: usage.exhausted ? colors.error : colors.onSurfaceVariant, fontSize: 12)),
          if (usage.fraction != null) LinearProgressIndicator(value: usage.fraction, minHeight: 4),
        ],
        SizedBox(height: 12, child: Center(child: catalog.busy || _working
            ? const LinearProgressIndicator(minHeight: 2) : null)),
        if (!_residential && query.isEmpty) ...[_smart(), const SizedBox(height: 12)],
        Expanded(child: visible.isEmpty
          ? const Center(child: Text('سروری پیدا نشد'))
          : ListView.builder(key: ValueKey(_residential), itemCount: visible.length,
              itemBuilder: (_, i) => _row(visible[i]))),
        _Notice(!link.online ? 'در انتظار اینترنت' :
            link.message == Connection.installationMessage && !install ? widget.notice :
            link.message ?? widget.notice),
        if (_mode == Mode.proxy && link.canTryTemporaryProxy)
          TextButton(key: const ValueKey('try-temporary-proxy'),
            onPressed: disabled ? null : () => _connect(temporary: true),
            child: const Text('اتصال موقت با تأیید مک')),
        const SizedBox(height: 12),
        WindowsActionButton(label: 'اتصال', height: 56, onPressed: disabled ? null : _connect),
      ]));
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: WindowBackground(
    child: AnimatedBuilder(
      animation: Listenable.merge([link, catalog, Maintenance.updates]),
      builder: (_, child) => Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(children: [
          _toolbar(),
          Expanded(child: link.phase == Phase.idle ? _locations() : ConnectedView(
            link: link, account: widget.account, notice: widget.notice, busy: _loading,
            onTimeZone: _timeZone, onServices: _services, onUsage: _usage,
            onSharing: () {
              if (link.sharing == null) {
                _settings(live: true);
              } else {
                showSharing(context, link);
              }
            },
          )),
        ]),
      )),
    ),
  ));
}
