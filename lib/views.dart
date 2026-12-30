import 'dart:async';
import 'dart:math';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import 'account.dart';
import 'appearance.dart';
import 'catalog.dart';
import 'connection.dart';
import 'country_info.dart';
import 'insights.dart';
import 'maintenance.dart';
import 'settings.dart';

const _red = Color(0xffcb3847);
const _bold = FontWeight.w700;
const _asset = 'branding/AppIcon.png';
const _version = String.fromEnvironment('APP_VERSION', defaultValue: '1.2.0');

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
      final finder = const {'manual', 'conflict', 'launchFailed'}.contains(outcome);
      Future<void> proceed() async {
        if (busy) return;
        refresh(() => busy = true);
        String? reply;
        try {
          if (finder) {
            if (await control.invokeMethod<bool>('openApplications') == true) reply = 'finder';
          } else {
            reply = await control.invokeMethod<String>('installApplication');
          }
        } catch (_) {}
        if (!dialog.mounted || ModalRoute.of(dialog)?.isCurrent != true) return;
        if (reply == 'opened' || reply == 'finder') {
          Navigator.pop(dialog, reply == 'opened');
          return;
        }
        refresh(() {
          busy = false;
          outcome = finder ? 'finderFailed' : reply ?? 'failed';
        });
      }

      final message = switch (outcome) {
        null => 'برای اتصال کامل یا اتصال برنامه‌های انتخابی، IRSPEEDY را در Applications نصب کنید. '
            'نسخهٔ نصب‌شده باز می‌شود و ممکن است لازم باشد دوباره وارد حساب شوید.\n\n'
            'بدون نصب هم می‌توانید از پروکسی سیستم استفاده کنید.',
        'manual' => 'در Finder برنامهٔ IRSPEEDY را به پوشهٔ Applications بکشید و از همان‌جا باز کنید.',
        'conflict' => 'در Applications فایلی با همین نام وجود دارد. پیش از جایگزینی، آن را در Finder بررسی کنید.',
        'launchFailed' => 'نسخهٔ نصب‌شده باز نشد. IRSPEEDY را از پوشهٔ Applications باز کنید.',
        'untrusted' => 'اصالت برنامه تأیید نشد. نسخهٔ رسمی IRSPEEDY را دوباره دانلود کنید.',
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
            if (outcome != 'untrusted' && outcome != 'finderFailed')
              FilledButton(onPressed: busy ? null : proceed,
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

class _Orbits extends CustomPainter {
  const _Orbits(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final pen = Paint()..style = PaintingStyle.stroke..strokeWidth = 1;
    for (var i = 0; i < 4; i++) {
      final radius = r * (0.53 + 0.145 * i);
      canvas.drawCircle(center, radius, pen..color = color.withAlpha(75 - i * 15));
      final p = center + Offset.fromDirection([4.3, 0.4, 2.8, 5.55][i], radius);
      canvas.drawCircle(p, 3.2, Paint()..color = color.withAlpha(170));
      canvas.drawCircle(p, 7, Paint()..color = color.withAlpha(24));
    }
  }
  @override
  bool shouldRepaint(_Orbits old) => old.color != color;
}

class LoginView extends StatefulWidget {
  const LoginView({super.key, required this.username, required this.password, required this.busy,
    required this.message, required this.remember, required this.onRemember, required this.onLogin, this.onRenew});
  final TextEditingController username, password;
  final bool busy, remember;
  final String? message;
  final ValueChanged<bool> onRemember;
  final VoidCallback onLogin;
  final VoidCallback? onRenew;
  @override
  State<LoginView> createState() => _LoginViewState();
}

class _LoginViewState extends State<LoginView> {
  bool _hidden = true;
  @override
  Widget build(BuildContext context) => Scaffold(body: LayoutBuilder(builder: (_, size) {
    final wide = size.maxWidth >= 760;
    final colors = _colors(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(flex: 11, child: Column(children: [
        const Align(alignment: Alignment.topLeft, child: Padding(padding: EdgeInsets.all(8), child: AppearanceMenu())),
        Expanded(child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 350),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (!wide) Center(child: Image.asset(_asset, height: 66)),
              const SizedBox(height: 12),
              const Text('ورود به IRSPEEDY', style: TextStyle(fontSize: 24, fontWeight: _bold)),
              const SizedBox(height: 4),
              Text('با حساب اسپیدی خود وارد شوید.', style: TextStyle(color: colors.onSurfaceVariant)),
              const SizedBox(height: 28),
              TextField(controller: widget.username, enabled: !widget.busy, autocorrect: false,
                enableSuggestions: false, textDirection: TextDirection.ltr, textAlign: TextAlign.right,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'نام کاربری', prefixIcon: Icon(Icons.person_outline))),
              const SizedBox(height: 16),
              TextField(controller: widget.password, enabled: !widget.busy, obscureText: _hidden,
                enableSuggestions: false, autocorrect: false, textDirection: TextDirection.ltr,
                textAlign: TextAlign.right, onSubmitted: (_) { if (!widget.busy) widget.onLogin(); },
                decoration: InputDecoration(labelText: 'رمز عبور', prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(tooltip: _hidden ? 'نمایش رمز عبور' : 'پنهان کردن رمز عبور',
                    icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 19),
                    onPressed: () => setState(() => _hidden = !_hidden)))),
              Row(children: [
                Checkbox(value: widget.remember, onChanged: widget.busy ? null : (v) => widget.onRemember(v ?? false)),
                TextButton(onPressed: widget.busy ? null : () => widget.onRemember(!widget.remember),
                  child: const Text('مرا به خاطر بسپار')),
              ]),
              _Notice(widget.message),
              const SizedBox(height: 8),
              FilledButton(onPressed: widget.busy ? null : widget.onLogin,
                child: Text(widget.busy ? 'در حال ورود' : 'ورود')),
              if (widget.onRenew != null) TextButton(onPressed: widget.onRenew, child: const Text('تمدید اشتراک')),
            ]),
          ),
        ))),
        Padding(padding: const EdgeInsets.all(14), child: Text('IRSPEEDY   /   v$_version',
          textDirection: TextDirection.ltr, style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant))),
      ])),
      if (wide) Expanded(flex: 10, child: DecoratedBox(
        decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topLeft,
          end: Alignment.bottomRight, colors: [Color(0xff0a193e), Color(0xff13377a), Color(0xff116a94)])),
        child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox.square(dimension: min(390.0, size.maxWidth * 0.42),
            child: CustomPaint(painter: const _Orbits(Color(0xff91ecff)),
              child: Center(child: Container(width: 128, height: 128, padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(33),
                  boxShadow: const [BoxShadow(blurRadius: 64, color: Color(0x6064cfff))]),
                child: Image.asset(_asset))))),
          const Text('IRSPEEDY', style: TextStyle(color: Colors.white, fontSize: 27,
            letterSpacing: 4, fontWeight: _bold)),
          const SizedBox(height: 8),
          const Text('برای مک', style: TextStyle(color: Color(0xffc7e7ff))),
        ])),
      )),
    ]);
  }));
}

class _Segments<T> extends StatelessWidget {
  const _Segments(this.options, this.value, this.onChanged);
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T>? onChanged;
  @override
  Widget build(BuildContext context) {
    final colors = _colors(context);
    return Container(padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: colors.onSurface.withAlpha(16), borderRadius: BorderRadius.circular(11)),
      child: Row(children: [
        for (final (item, title) in options)
          Expanded(child: Semantics(selected: item == value, button: true, child: Material(
            color: item == value ? colors.surface : Colors.transparent,
            elevation: item == value ? 1 : 0, shadowColor: const Color(0x44000000),
            borderRadius: BorderRadius.circular(8), child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onChanged == null || item == value ? null : () => onChanged!(item),
              child: SizedBox(height: 32, child: Center(child: Text(title,
                style: TextStyle(fontSize: 12, fontWeight: item == value ? _bold : FontWeight.normal,
                  color: item == value ? colors.primary : colors.onSurfaceVariant),
                overflow: TextOverflow.ellipsis))),
            ),
          ))),
      ]));
  }
}

String _validity(AccountSession account) {
  final left = account.remaining;
  if (left == null) return 'از اولین اتصال';
  if (left <= Duration.zero) return 'منقضی شده';
  if (left.inDays > 0) return '${faDigits(left.inDays)} روز';
  if (left.inHours > 0) return '${faDigits(left.inHours)} ساعت';
  if (left.inMinutes > 0) return '${faDigits(left.inMinutes)} دقیقه';
  return 'کمتر از یک دقیقه';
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
    this.onRenew,
    this.onUsage,
  });
  final AccountSession account;
  final Connection link;
  final bool busy;
  final String? notice;
  final VoidCallback onLogout;
  final VoidCallback? onMaintenance, onRenew;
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
  String? _selected;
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
      builder: (context) => NetworkSettings(link: link, live: live, pickOnOpen: applications)));
    if (saved != true || !mounted) return;
    if (live) {
      if (link.sharing != null) await showSharing(context, link);
      return;
    }
    setState(() {
      if (applications && !link.preferences.gaming && link.preferences.apps.isNotEmpty) {
        _mode = Mode.perApp;
      } else if (link.preferences.requiresTunnel || link.sharing?.hotspot == true || _mode == Mode.perApp) {
        _mode = Mode.tunnel;
      }
    });
  }

  void _chooseMode(Mode mode) {
    if (mode == Mode.proxy && (link.preferences.requiresTunnel || link.sharing?.hotspot == true)) {
      unawaited(_settings());
      return;
    }
    if (mode == Mode.perApp && (link.preferences.apps.isEmpty || link.preferences.gaming)) {
      unawaited(_settings(applications: true));
    } else {
      setState(() => _mode = mode);
    }
  }

  Future<void> _connect() async {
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
      if (!mounted || _loading || _picked == null || widget.account.expired || _picked!.quotaExhausted) return;
    }
    await link.start(_choices, _picked, _mode);
  }

  Widget _toolbar(bool wide) {
    final colors = _colors(context);
    final account = widget.account;
    final expires = account.expiresAt;
    final info = [account.username, account.plan, _validity(account),
      if (expires != null) jalaliTehran(expires)].where((s) => s.isNotEmpty).join('   ·   ');
    return Container(
      padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 10, vertical: 8),
      decoration: BoxDecoration(color: colors.surface, border: Border(bottom: BorderSide(color: colors.outlineVariant))),
      child: Row(children: [
        Image.asset(_asset, height: 34, excludeFromSemantics: true),
        const SizedBox(width: 10),
        Expanded(child: Tooltip(message: info, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('IRSPEEDY   v$_version', textDirection: TextDirection.ltr,
              style: TextStyle(fontWeight: _bold, letterSpacing: 0.6, fontSize: 13)),
          Text(info, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
        ]))),
        if (widget.onRenew != null) IconButton(tooltip: 'تمدید اشتراک',
          onPressed: _loading ? null : widget.onRenew, icon: const Icon(Icons.autorenew, size: 20)),
        IconButton(tooltip: 'مصرف برنامه‌ها', onPressed: _usage, icon: const Icon(Icons.bar_chart_rounded, size: 21)),
        const AppearanceMenu(),
        if (link.phase == Phase.idle) ...[
          IconButton(tooltip: 'تنظیمات اتصال', onPressed: _loading ? null : () => _settings(),
            icon: const Icon(Icons.tune_rounded, size: 20)),
          IconButton(tooltip: 'حساب و به‌روزرسانی', onPressed: _loading ? null : widget.onMaintenance,
            icon: Badge(isLabelVisible: Maintenance.updates.available != null,
              child: const Icon(Icons.manage_accounts_outlined, size: 20))),
        ],
        IconButton(tooltip: 'خروج از حساب', onPressed: _loading ? null : _logout,
            icon: const Icon(Icons.logout_rounded, size: 19)),
      ]),
    );
  }

  Future<void> _usage() => showDialog<void>(context: context, builder: (dialog) =>
    AnimatedBuilder(animation: link, builder: (_, child) {
      final rows = link.apps.totals.entries.toList()..sort((a,b) =>
          (b.value.up + b.value.down).compareTo(a.value.up + a.value.down));
      final maxBytes = rows.isEmpty ? 1 : max(1, rows.first.value.up + rows.first.value.down);
      return AlertDialog(title: const Text('مصرف برنامه‌ها'),
        content: SizedBox(width: 440, height: 320, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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

  Widget _row(ServerPool? pool, {bool locked = false}) {
    final colors = _colors(context);
    final selected = _selected == pool?.id;
    final ms = pool == null ? null : catalog.latency(pool);
    final warning = pool?.quotaExhausted == true;
    final latency = ms == null ? colors.onSurfaceVariant
        : ms < 150 ? _green(context) : ms < 350 ? Colors.orange.shade700 : colors.error;
    final label = pool == null ? 'انتخاب هوشمند' : poolLabel(pool);
    final details = pool == null ? 'انتخاب از چند کشور' : countryInfo(poolCode(pool))?.label;
    return Padding(key: ValueKey(pool?.id ?? 'smart'), padding: const EdgeInsets.symmetric(vertical: 2),
      child: Semantics(selected: selected, button: true, child: Material(
        color: selected ? colors.primary.withAlpha(25) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(borderRadius: BorderRadius.circular(10),
          onTap: locked || _loading || warning ? null : () => setState(() => _selected = pool?.id),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
            child: Row(children: [
              SizedBox(width: 32, child: pool == null
                ? Icon(Icons.bolt_rounded, size: 24, color: colors.primary)
                : Text(poolFlag(pool), style: const TextStyle(fontSize: 22, height: 1.15, fontFamily: 'Apple Color Emoji'))),
              const SizedBox(width: 8),
              Expanded(child: Tooltip(message: details ?? label,
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontWeight: selected ? _bold : FontWeight.normal,
                    fontSize: 14, color: selected ? colors.primary : colors.onSurface)))),
              if (warning) Icon(Icons.lock_outline_rounded, color: colors.error, size: 16)
              else if (ms != null) Text(faDigits(ms) + ' ms', textDirection: TextDirection.ltr,
                style: TextStyle(fontWeight: _bold, fontSize: 12, color: latency))
              else if (pool != null && catalog.failed(pool))
                Text('ناموفق', style: TextStyle(color: colors.error, fontSize: 12))
              else if (pool != null) Text(catalog.busy ? '…' : '—'),
              const SizedBox(width: 6),
              SizedBox(width: 16, child: selected ? Icon(Icons.check_rounded, color: colors.primary, size: 17) : null),
            ]),
          ),
        ),
      )));
  }

  Widget _locations(bool wide) {
    final colors = _colors(context);
    final locked = link.phase != Phase.idle;
    final query = faDigits(_query.text.trim().toLowerCase());
    final visible = catalog.ordered(_choices).where((p) =>
        faDigits([poolLabel(p), p.country, p.title].join(' ').toLowerCase()).contains(query)).toList();
    final usage = widget.account.usage;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (wide) ...[
        Row(children: [
          const Text('موقعیت‌ها', style: TextStyle(fontWeight: _bold, fontSize: 17)),
          const Spacer(),
          Text(faDigits(visible.length), style: TextStyle(color: colors.onSurfaceVariant)),
        ]),
        const SizedBox(height: 14),
      ],
      if (_hasHome && _hasRegular) ...[
        _Segments<bool>(const [(false, 'سرورهای عادی'), (true, 'آی‌پی خانگی')], _residential, locked || _loading ? null : (value) {
          setState(() {
            _residential = value;
            _selected = null;
            _query.clear();
          });
          _scheduleCheck();
        }),
        const SizedBox(height: 9),
      ],
      if (_residential && usage != null) ...[
        Text(usage.exhausted ? 'حجم آی‌پی خانگی تمام شده است.' : usage.label,
          style: TextStyle(color: usage.exhausted ? colors.error : colors.onSurfaceVariant, fontSize: 12)),
        const SizedBox(height: 6),
        if (usage.fraction != null) LinearProgressIndicator(value: usage.fraction, minHeight: 4),
        const SizedBox(height: 10),
      ],
      Row(children: [
        Expanded(child: TextField(controller: _query, onChanged: (_) => setState(() {}),
          decoration: InputDecoration(hintText: 'جستجوی موقعیت', isDense: true,
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            suffixIcon: query.isEmpty ? null : IconButton(tooltip: 'پاک کردن جستجو',
              onPressed: () => setState(_query.clear), icon: const Icon(Icons.close, size: 16))))),
        IconButton(tooltip: 'بررسی مجدد', onPressed: _loading || locked || !link.online ? null : _refresh,
          icon: const Icon(Icons.refresh_rounded, size: 20)),
      ]),
      const SizedBox(height: 7),
      if (catalog.busy || _working) const LinearProgressIndicator(minHeight: 2)
      else const SizedBox(height: 2),
      const SizedBox(height: 3),
      if (query.isEmpty && !_residential) _row(null, locked: locked),
      Expanded(child: visible.isEmpty
        ? const Center(child: Text('موقعیتی پیدا نشد'))
        : ListView.builder(key: ValueKey(_residential), itemCount: visible.length,
            itemBuilder: (_, i) => _row(visible[i], locked: locked))),
    ]);
  }
  String get _hint {
    if (!link.online) return 'در انتظار اینترنت';
    if (_residential && _picked == null) return 'یکی از موقعیت‌های خانگی را انتخاب کنید.';
    if (_mode != Mode.proxy && link.needsInstallation) return Connection.installationMessage;
    if (link.sharing?.hotspot == true) return 'هات‌اسپات برای اتصال بعدی انتخاب شده است.';
    if (link.sharing != null) return 'اشتراک پروکسی برای اتصال بعدی روشن است.';
    if (_mode == Mode.perApp) return 'فقط برنامه‌های انتخابی و ارتباط‌های ناشناس از اتصال امن استفاده می‌کنند.';
    if (link.preferences.gaming) return 'حالت بازی روشن است. بیشتر ارتباط‌ها مستقیم هستند.';
    if (link.preferences.split) return 'اتصال امن برای برنامه‌های انتخابی روشن است.';
    return _mode == Mode.proxy ? 'فقط برنامه‌هایی که از پروکسی مک استفاده می‌کنند.'
        : 'این اتصال ترافیک مک را پوشش می‌دهد.';
  }

  Widget _power({required bool wide}) {
    final colors = _colors(context);
    final connected = link.phase == Phase.connected;
    final idle = link.phase == Phase.idle;
    final waiting = !idle && !connected;
    final disabled = _loading || link.phase == Phase.stopping || (idle && (!link.online || widget.account.expired ||
        _choices.isEmpty || (_residential && (_picked == null || _picked!.quotaExhausted))));
    final label = switch (link.phase) {
      Phase.connected => 'قطع اتصال',
      Phase.starting || Phase.reconnecting => 'انصراف',
      Phase.stopping => 'در حال قطع',
      Phase.idle => 'اتصال',
    };
    final tone = connected ? _green(context) : colors.primary;
    final action = FilledButton(
      onPressed: disabled ? null : () {
        if (idle) { unawaited(_connect()); } else { unawaited(link.stop()); }
      },
      style: FilledButton.styleFrom(
        backgroundColor: connected ? _red : const Color(0xff1261d6),
        foregroundColor: Colors.white,
        minimumSize: Size(0, wide ? 50 : 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (waiting) const SizedBox.square(dimension: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
        else const Icon(Icons.power_settings_new_rounded, size: 20),
        const SizedBox(width: 8),
        Text(label, style: const TextStyle(fontSize: 15, fontWeight: _bold)),
      ]),
    );
    if (!wide) return action;
    return Column(children: [
      SizedBox.square(dimension: connected ? 126 : 200,
        child: CustomPaint(painter: _Orbits(tone), child: Center(child: AnimatedContainer(
          duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic,
          width: connected ? 66 : 102, height: connected ? 66 : 102,
          decoration: BoxDecoration(shape: BoxShape.circle, color: tone.withAlpha(23),
            boxShadow: [BoxShadow(color: tone.withAlpha(38), blurRadius: 44, spreadRadius: 14)]),
          child: AnimatedSwitcher(duration: const Duration(milliseconds: 240), child: Icon(
            connected ? Icons.verified_user_rounded : waiting ? Icons.sync_rounded : Icons.shield_outlined,
            key: ValueKey(link.phase), size: connected ? 37 : 53, color: tone)),
        )))),
      const SizedBox(height: 12),
      SizedBox(width: 245, child: action),
    ]);
  }

  Widget _modes() => _Segments<Mode>([
    (Mode.tunnel, link.preferences.split ? 'تونل انتخابی' : link.preferences.gaming ? 'حالت بازی' : 'اتصال کامل'), (Mode.proxy, 'پروکسی سیستم'), (Mode.perApp, 'برنامه‌ها'),
  ], _mode, _loading ? null : _chooseMode);

  Widget _ready(bool wide) {
    final picked = _picked;
    final details = picked == null ? null : countryInfo(poolCode(picked))?.label;
    final colors = _colors(context);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (wide) ...[
        Text(picked == null ? _residential ? 'انتخاب موقعیت' : 'انتخاب هوشمند'
            : poolFlag(picked) + '  ' + poolLabel(picked),
          textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 23, fontWeight: _bold)),
        const SizedBox(height: 6),
        Text(details ?? (_residential ? 'آی‌پی خانگی' : 'اتصال از میان موقعیت‌های در دسترس'),
          textAlign: TextAlign.center, style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13)),
        const SizedBox(height: 16),
        _power(wide: true),
        const SizedBox(height: 31),
      ],
      _modes(),
      const SizedBox(height: 9),
      Text(_hint, maxLines: 2, overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
      if (_mode == Mode.perApp || (wide && link.preferences.split))
        TextButton(onPressed: () => _settings(applications: true),
          child: Text('ویرایش برنامه‌ها  ·  ' + faDigits(link.preferences.apps.length))),
      _Notice(link.message == Connection.installationMessage ? widget.notice : link.message ?? widget.notice),
      if (!wide) ...[const SizedBox(height: 9), _power(wide: false)],
    ]);
  }

  Widget _metric(String title, String value, IconData icon) => Expanded(child: Column(children: [
    Icon(icon, size: 18, color: _colors(context).primary),
    const SizedBox(height: 5),
    Text(value, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 15,
        fontWeight: _bold, fontFeatures: [FontFeature.tabularFigures()])),
    Text(title, style: TextStyle(fontSize: 11, color: _colors(context).onSurfaceVariant)),
  ]));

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

  Widget _status(bool wide) {
    final pool = link.active ?? _picked;
    final connected = link.phase == Phase.connected;
    final elapsed = link.uptime.elapsed;
    final time = [elapsed.inHours, elapsed.inMinutes % 60, elapsed.inSeconds % 60]
        .map((n) => n.toString().padLeft(2, '0')).join(':');
    final title = switch (link.phase) {
      Phase.connected => 'متصل',
      Phase.starting => 'در حال اتصال',
      Phase.stopping => 'در حال قطع',
      Phase.reconnecting => link.online ? 'در حال اتصال دوباره' : 'در انتظار اینترنت',
      _ => '',
    };
    final colors = _colors(context);
    final mode = link.mode == Mode.proxy ? 'پروکسی سیستم' : link.mode == Mode.perApp ? 'برنامه‌ها'
        : link.preferences.gaming ? 'بازی' : link.preferences.split ? 'برنامه‌های انتخابی' : 'اتصال کامل';
    final location = link.automatic || pool == null ? 'انتخاب هوشمند' : poolFlag(pool) + '  ' + poolLabel(pool);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(title, textAlign: TextAlign.center, style: TextStyle(fontWeight: _bold, fontSize: 22,
        color: connected ? _green(context) : colors.primary)),
      Text('$location   ·   $mode', maxLines: 1, overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center, style: TextStyle(color: colors.onSurfaceVariant)),
      const SizedBox(height: 12),
      _power(wide: wide),
      if (connected) ...[
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
          decoration: BoxDecoration(color: colors.surface, borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.outlineVariant)),
          child: Column(children: [
            Row(children: [
              _metric('مدت زمان اتصال', faDigits(time), Icons.schedule_outlined),
              _metric('دریافت', formatBytes(link.traffic.down), Icons.south_rounded),
              _metric('ارسال', formatBytes(link.traffic.up), Icons.north_rounded),
            ]),
            const Divider(height: 24),
            Row(children: [
              const SizedBox(width: 13),
              const Text('آی‌پی خروجی', style: TextStyle(fontSize: 12)),
              const SizedBox(width: 10),
              Expanded(child: SelectableText(link.exit.ip ??
                  (link.exit.locating || !link.exit.requested ? 'در حال دریافت…' : 'نامشخص'),
                textDirection: TextDirection.ltr, textAlign: TextAlign.left,
                style: const TextStyle(fontSize: 13, fontWeight: _bold))),
              IconButton(tooltip: 'دریافت دوباره', onPressed: link.exit.locating ? null : link.locate,
                icon: const Icon(Icons.refresh_rounded, size: 18)),
            ]),
            if (link.zoneChanged || link.exit.zone != null)
              TextButton.icon(onPressed: link.zoneBusy ? null : _timeZone,
                icon: const Icon(Icons.public, size: 17),
                label: Text(link.zoneChanged ? 'بازگرداندن ساعت مک' : 'هماهنگی ساعت با ' + link.exit.zone!)),
          ]),
        ),
        const SizedBox(height: 10),
        Wrap(alignment: WrapAlignment.center, spacing: 10, runSpacing: 4, children: [
          OutlinedButton.icon(onPressed: _services, icon: const Icon(Icons.fact_check_outlined, size: 17),
            label: const Text('بررسی دسترسی')),
          OutlinedButton.icon(onPressed: link.shareBusy ? null : () {
            if (link.sharing == null) { _settings(live: true); } else { showSharing(context, link); }
          }, icon: const Icon(Icons.wifi_tethering_rounded, size: 17),
            label: Text(link.sharing == null ? 'اشتراک اتصال' : 'جزئیات اشتراک')),
        ]),
        if (!wide && _residential && widget.account.usage != null)
          Text(widget.account.usage!.label, textAlign: TextAlign.center),
      ],
      _Notice(link.message ?? widget.notice),
    ]);
  }

  Widget _session(bool wide) => Center(child: SingleChildScrollView(
    padding: EdgeInsets.symmetric(vertical: 14, horizontal: wide ? 30 : 16),
    child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440),
      child: link.phase == Phase.idle ? _ready(wide) : _status(wide))));

  @override
  Widget build(BuildContext context) => Scaffold(body: AnimatedBuilder(
    animation: Listenable.merge([link, catalog, Maintenance.updates]),
    builder: (_, child) => LayoutBuilder(builder: (_, size) {
      final wide = size.maxWidth >= 800;
      final colors = _colors(context);
      return Column(children: [
        _toolbar(wide),
        Expanded(child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(width: (size.maxWidth * 0.34).clamp(300.0, 390.0).toDouble(),
                padding: const EdgeInsets.fromLTRB(17, 21, 17, 12),
                decoration: BoxDecoration(color: colors.surface,
                  border: Border(left: BorderSide(color: colors.outlineVariant))),
                child: _locations(true)),
              Expanded(child: _session(true)),
            ])
          : link.phase == Phase.idle
          ? Padding(padding: const EdgeInsets.all(14), child: Column(children: [
              Expanded(child: _locations(false)),
              const SizedBox(height: 8),
              _ready(false),
            ]))
          : _session(false)),
      ]);
    }),
  ));
}
