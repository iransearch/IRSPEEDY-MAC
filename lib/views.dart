import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import 'account.dart';
import 'catalog.dart';
import 'connection.dart';
import 'settings.dart';

const blue = Color(0xff22439e);
const navy = Color(0xff142347);
const _muted = Color(0xff596987);
const _line = Color(0xffdce4f2);
const _soft = Color(0xffecf3ff);
const _green = Color(0xff078657);
const _red = Color(0xffc5262b);
const _bold = FontWeight.w700;
const _asset = 'branding/AppIcon.png';
const _version = String.fromEnvironment('APP_VERSION', defaultValue: '1.0.0');

Future<bool> confirm(BuildContext context, String title, String body, String action) async {
  return await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(title, style: const TextStyle(fontWeight: _bold, color: navy, fontSize: 18)),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('انصراف')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: _red),
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(action),
        ),
      ],
    ),
  ) ?? false;
}

class _Frame extends StatelessWidget {
  const _Frame(this.child);
  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: DecoratedBox(
      decoration: const BoxDecoration(gradient: LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [Colors.white, Color(0xfff6f9fd)],
      )),
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Padding(padding: const EdgeInsets.fromLTRB(19, 10, 19, 16), child: child),
          ),
        ),
      ),
    ),
  );
}

class _Brand extends StatelessWidget {
  const _Brand();
  @override
  Widget build(BuildContext context) => const Row(
    textDirection: TextDirection.ltr,
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    children: [
      Text('IRSPEEDY', style: TextStyle(color: navy, fontSize: 15, fontWeight: _bold)),
      SizedBox(width: 7),
      Text('v$_version', style: TextStyle(color: _muted, fontSize: 11)),
    ],
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String? text;

  @override
  Widget build(BuildContext context) {
    if (text == null || text!.isEmpty) return const SizedBox.shrink();
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(text!, style: const TextStyle(color: _red, fontSize: 13),
            maxLines: 3, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action(this.title, this.icon, this.onTap, {this.color = blue, this.busy = false});
  final String title;
  final IconData icon;
  final VoidCallback? onTap;
  final Color color;
  final bool busy;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(14),
      boxShadow: [
        if (onTap != null)
          BoxShadow(color: color.withAlpha(49), offset: const Offset(0, 7), blurRadius: 16),
      ],
    ),
    child: FilledButton(
      onPressed: onTap,
      style: FilledButton.styleFrom(
        minimumSize: const Size(double.infinity, 51),
        backgroundColor: color,
        foregroundColor: Colors.white,
        disabledBackgroundColor: color.withAlpha(160),
        disabledForegroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Text(title, style: const TextStyle(fontSize: 16, fontWeight: _bold)),
        const SizedBox(width: 12),
        if (busy)
          const SizedBox.square(dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
        else
          Icon(icon, size: 19, textDirection: TextDirection.ltr),
      ]),
    ),
  );
}

InputDecoration _input(String hint, IconData icon, [Widget? suffix]) {
  OutlineInputBorder edge(Color color) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(13), borderSide: BorderSide(color: color),
  );
  return InputDecoration(
    hintText: hint, hintStyle: const TextStyle(color: _muted, fontSize: 13),
    filled: true, fillColor: Colors.white,
    isDense: true,
    prefixIcon: Icon(icon, color: _muted, size: 19),
    suffixIcon: suffix,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    border: edge(_line), enabledBorder: edge(_line), focusedBorder: edge(blue),
  );
}

class LoginView extends StatefulWidget {
  const LoginView({
    super.key,
    required this.username,
    required this.password,
    required this.busy,
    required this.message,
    required this.remember,
    required this.onRemember,
    required this.onLogin,
  });

  final TextEditingController username;
  final TextEditingController password;
  final bool busy;
  final String? message;
  final bool remember;
  final ValueChanged<bool> onRemember;
  final VoidCallback onLogin;

  @override
  State<LoginView> createState() => _LoginViewState();
}

class _LoginViewState extends State<LoginView> {
  bool _hidden = true;

  @override
  Widget build(BuildContext context) => _Frame(Column(children: [
    Row(children: [
      Image.asset(_asset, height: 29, excludeFromSemantics: true),
      const Spacer(),
      const _Brand(),
    ]),
    Expanded(
      child: LayoutBuilder(builder: (context, size) {
        final logo = (size.maxHeight - 404).clamp(112.0, 207.0).toDouble();
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 395),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(
                  child: Container(
                    width: logo, height: logo, padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Colors.white, Color(0xffe6eeff)],
                        begin: Alignment.topCenter, end: Alignment.bottomCenter,
                      ),
                      borderRadius: BorderRadius.circular(logo / 4),
                      border: Border.all(color: const Color(0xffdae5ff)),
                      boxShadow: const [
                        BoxShadow(blurRadius: 32, offset: Offset(0, 16), color: Color(0x3022439e)),
                      ],
                    ),
                    child: Image.asset(_asset, fit: BoxFit.contain, excludeFromSemantics: true),
                  ),
                ),
                const SizedBox(height: 23),
                const Text('IRSPEEDY', textAlign: TextAlign.center,
                    style: TextStyle(color: navy, fontSize: 22, fontWeight: _bold)),
                const Text('دسترسی امن و پرسرعت به اینترنت', textAlign: TextAlign.center,
                    style: TextStyle(color: _muted, fontSize: 14)),
                const SizedBox(height: 16),
                const Text('نام کاربری', style: TextStyle(color: _muted, fontWeight: _bold)),
                const SizedBox(height: 4),
                TextField(
                  controller: widget.username, enabled: !widget.busy,
                  textInputAction: TextInputAction.next, autocorrect: false,
                  textDirection: TextDirection.ltr, textAlign: TextAlign.right,
                  decoration: _input('نام کاربری خود را وارد کنید', Icons.person_outline),
                ),
                const SizedBox(height: 14),
                const Text('رمز عبور', style: TextStyle(color: _muted, fontWeight: _bold)),
                const SizedBox(height: 4),
                TextField(
                  controller: widget.password, enabled: !widget.busy, obscureText: _hidden,
                  enableSuggestions: false, autocorrect: false,
                  textDirection: TextDirection.ltr, textAlign: TextAlign.right,
                  onSubmitted: (_) { if (!widget.busy) widget.onLogin(); },
                  decoration: _input('••••••••', Icons.lock_outline,
                    IconButton(
                      tooltip: _hidden ? 'نمایش رمز عبور' : 'پنهان کردن رمز عبور',
                      icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                          color: _muted, size: 19),
                      onPressed: () => setState(() => _hidden = !_hidden),
                    ),
                  ),
                ),
                Row(children: [
                  Checkbox(value: widget.remember, activeColor: blue,
                    onChanged: widget.busy ? null : (value) => widget.onRemember(value ?? false)),
                  TextButton(
                    onPressed: widget.busy ? null : () => widget.onRemember(!widget.remember),
                    child: const Text('مرا به خاطر بسپار', style: TextStyle(color: _muted)),
                  ),
                ]),
                _Notice(widget.message),
                _Action(widget.busy ? 'در حال ورود' : 'ورود', Icons.arrow_back_rounded,
                    widget.busy ? null : widget.onLogin, busy: widget.busy),
              ]),
            ),
          ),
        );
      }),
    ),
  ]));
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
  });
  final AccountSession account;
  final Connection link;
  final bool busy;
  final String? notice;
  final VoidCallback onLogout;
  final VoidCallback? onMaintenance;
  final Future<void> Function() onRefresh;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  final _query = TextEditingController();
  bool _residential = false;
  bool _refreshing = false;
  String? _selected;
  int _revision = 0;
  late Mode _mode;
  late Timer _ticker;

  Connection get link => widget.link;
  ServerCatalog get catalog => link.catalog;
  bool get _loading => widget.busy || _refreshing;
  bool get _hasHome => widget.account.pools.any((p) => p.residential);
  bool get _hasRegular => widget.account.pools.any((p) => !p.residential);
  List<ServerPool> get _choices =>
      widget.account.pools.where((p) => p.residential == _residential).toList();

  @override
  void initState() {
    super.initState();
    _mode = link.mode;
    _residential = !_hasRegular;
    _scheduleCheck();
    _ticker = Timer.periodic(const Duration(seconds: 1), (timer) {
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

  void _scheduleCheck() {
    final id = ++_revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || id != _revision || link.phase != Phase.idle ||
          widget.account.expired || _loading) return;
      unawaited(catalog.check(_choices, link.core.test));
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
    _ticker.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _settings() async {
    if (_loading || link.phase != Phase.idle) return;
    final saved = await Navigator.push<bool>(context, MaterialPageRoute(
      builder: (context) => NetworkSettings(link: link)));
    if (saved == true && mounted && (link.preferences.requiresTunnel || link.sharing?.hotspot == true)) {
      setState(() => _mode = Mode.tunnel);
    }
  }

  Widget _header() => Row(children: [
    Image.asset(_asset, height: 38, excludeFromSemantics: true),
    const SizedBox(width: 10),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const _Brand(),
      Text([widget.account.username, widget.account.plan, _validity(widget.account)]
          .where((s) => s.isNotEmpty).join('  ·  '), maxLines: 1,
          overflow: TextOverflow.ellipsis, style: const TextStyle(color: _muted, fontSize: 12)),
    ])),
    if (link.phase == Phase.idle) ...[
      IconButton(tooltip: 'تنظیمات اتصال', onPressed: _loading ? null : _settings,
        icon: const Icon(Icons.tune_rounded, size: 21, color: blue)),
      IconButton(tooltip: 'حساب و به‌روزرسانی', onPressed: _loading ? null : widget.onMaintenance,
        icon: const Icon(Icons.manage_accounts_outlined, size: 21, color: _muted)),
    ] else if (link.phase == Phase.connected && link.sharing != null)
      IconButton(tooltip: 'جزئیات اشتراک', onPressed: () => showSharing(context, link),
        icon: const Icon(Icons.wifi_tethering, color: blue)),
    IconButton(tooltip: 'خروج از حساب', onPressed: widget.busy ? null : _logout,
        icon: const Icon(Icons.logout_rounded, size: 20, color: _muted)),
  ]);

  Widget _picker<T>(List<(T, String, IconData)> items, T current, ValueChanged<T> choose) =>
      Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(12),
            color: const Color(0xffe9eef8)),
        child: Row(children: [
          for (final (value, label, icon) in items)
            Expanded(child: Semantics(
              selected: current == value, button: true,
              child: Material(
                color: current == value ? Colors.white : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: _loading || current == value ? null : () => choose(value),
                  child: SizedBox(height: 34, child: Row(mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, color: current == value ? blue : _muted, size: 17),
                      const SizedBox(width: 6),
                      Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: current == value ? blue : _muted,
                              fontSize: 13, fontWeight: _bold))),
                    ])),
                ),
              ),
            )),
        ]),
      );

  Widget _row(ServerPool? pool, {String? fastest}) {
    final smart = pool == null;
    final selected = _selected == pool?.id;
    final ms = pool == null ? null : catalog.latency(pool);
    final failed = pool != null && catalog.failed(pool);
    final color = ms == null ? _muted :
        ms < 150 ? _green : (ms < 350 ? const Color(0xffa25400) : _red);
    return Padding(
      key: ValueKey(pool?.id ?? 'smart'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Semantics(
        selected: selected, button: true,
        child: Material(
          color: selected ? _soft : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
            side: BorderSide(color: selected ? const Color(0xffbdceff) : _line, width: 0.75),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(13),
            onTap: _loading ? null : () => setState(() => _selected = pool?.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(children: [
                Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    color: selected ? blue : const Color(0xffb7c3d6), size: 20),
                const SizedBox(width: 10),
                if (pool != null) ...[
                  Text(poolFlag(pool), style: const TextStyle(fontSize: 25, height: 1.15,
                      fontFamily: 'Apple Color Emoji')),
                  const SizedBox(width: 9),
                ],
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(pool == null ? 'انتخاب هوشمند' : poolLabel(pool),
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: navy, fontSize: 15, fontWeight: _bold)),
                  if (smart)
                    Text(fastest ?? 'سریع‌ترین موقعیت در دسترس', maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: blue, fontSize: 12)),
                ])),
                if (smart)
                  const Icon(Icons.bolt_rounded, size: 26, color: Color(0xffffb000))
                else if (ms != null)
                  Text('${faDigits(ms)} ms', textDirection: TextDirection.ltr,
                      style: TextStyle(fontWeight: _bold, fontSize: 12, color: color))
                else if (failed)
                  const Text('ناموفق', style: TextStyle(color: _red, fontSize: 12))
                else
                  Text(catalog.busy ? '…' : '—', style: const TextStyle(color: _muted)),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chooser() {
    final choices = _choices;
    final query = faDigits(_query.text.trim().toLowerCase());
    final visible = catalog.ordered(choices).where((p) =>
        faDigits('${poolLabel(p)} ${p.country} ${p.title}'.toLowerCase()).contains(query)).toList();
    final fastest = catalog.fastest(choices);
    final picked = choices.where((p) => p.id == _selected).firstOrNull;
    return Column(children: [
      if (_hasHome && _hasRegular) ...[
        _picker<bool>(const [
          (false, 'سرورهای عادی', Icons.public_rounded),
          (true, 'آی‌پی خانگی', Icons.home_outlined),
        ], _residential, (value) {
          setState(() {
            _residential = value;
            _selected = null;
            _query.clear();
          });
          _scheduleCheck();
        }),
        const SizedBox(height: 9),
      ],
      Row(children: [
        Expanded(child: TextField(
          controller: _query, onChanged: (_) => setState(() {}),
          decoration: _input('جستجوی سرورها', Icons.search_rounded,
              query.isEmpty ? null : IconButton(
                tooltip: 'پاک کردن جستجو', icon: const Icon(Icons.close, size: 17),
                onPressed: () => setState(_query.clear),
              )),
        )),
        const SizedBox(width: 6),
        IconButton(
          tooltip: 'بررسی مجدد', onPressed: _loading ? null : _refresh,
          icon: const Icon(Icons.refresh_rounded, color: blue),
        ),
      ]),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: catalog.busy || _loading
            ? const LinearProgressIndicator(minHeight: 2, color: blue, backgroundColor: _line)
            : const SizedBox(height: 2),
      ),
      if (query.isEmpty) _row(null, fastest: fastest == null ? null : poolLabel(fastest)),
      Expanded(child: visible.isEmpty
          ? const Center(child: Text('موقعیتی پیدا نشد', style: TextStyle(color: _muted)))
          : ListView.builder(
              key: ValueKey(_residential), padding: const EdgeInsets.symmetric(vertical: 3),
              itemCount: visible.length, itemBuilder: (_, index) => _row(visible[index]),
            )),
      const SizedBox(height: 8),
      _picker<Mode>(const [
        (Mode.tunnel, 'اتصال کامل', Icons.shield_outlined),
        (Mode.proxy, 'پروکسی سیستم', Icons.language_rounded),
      ], _mode, (value) => setState(() => _mode = value)),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(link.sharing?.hotspot == true ? 'هات‌اسپات برای اتصال بعدی انتخاب شده است.'
            : link.sharing != null ? 'اشتراک پروکسی برای اتصال بعدی روشن است.'
            : link.preferences.gaming ? 'حالت بازی روشن است. بیشتر ارتباط‌ها مستقیم هستند.'
            : link.preferences.split ? 'انتخاب برنامه‌ها روشن است. سایر برنامه‌های شناخته‌شده مستقیم وصل می‌شوند.'
            : _mode == Mode.proxy
            ? 'فقط برنامه‌هایی که از پروکسی سیستم استفاده می‌کنند.'
            : 'برای اتصال در سراسر مک ممکن است اجازهٔ شما لازم باشد.',
            style: const TextStyle(color: _muted, fontSize: 12), textAlign: TextAlign.center),
      ),
      _Notice(widget.notice ?? link.message),
      _Action('اتصال', Icons.arrow_back_rounded,
        _loading || widget.account.expired || choices.isEmpty ? null : () {
          if (!widget.account.expired) unawaited(link.start(choices, picked, _mode));
        }),
    ]);
  }

  Widget _status() {
    final connected = link.phase == Phase.connected;
    final stopping = link.phase == Phase.stopping;
    final accent = connected ? _green : blue;
    final pool = link.active ?? _choices.where((p) => p.id == _selected).firstOrNull;
    final elapsed = link.uptime.elapsed;
    final time = [elapsed.inHours, elapsed.inMinutes % 60, elapsed.inSeconds % 60]
        .map((n) => n.toString().padLeft(2, '0')).join(':');
    final details = <(String, String, IconData)>[
      if (connected) ('مدت زمان اتصال', faDigits(time), Icons.schedule_outlined),
      if (connected) ('دریافت  /  ارسال', formatBytes(link.traffic.down) + '  /  ' +
          formatBytes(link.traffic.up), Icons.swap_vert_rounded),
      ('نوع اتصال', link.preferences.gaming ? 'بازی' : link.preferences.split ? 'برنامه‌های انتخابی'
          : link.mode == Mode.tunnel ? 'اتصال کامل' : 'پروکسی سیستم',
          Icons.language_rounded),
      ('اعتبار باقی‌مانده', _validity(widget.account), Icons.shield_outlined),
    ];
    return Column(children: [
      Expanded(child: LayoutBuilder(builder: (context, size) {
        final diameter = min(268.0, min(size.maxWidth, size.maxHeight) * .80);
        return Center(child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
          Container(
            width: diameter, height: diameter,
            decoration: BoxDecoration(
              color: Colors.white, shape: BoxShape.circle, border: Border.all(color: accent.withAlpha(48)),
              boxShadow: [BoxShadow(color: accent.withAlpha(45),
                  offset: const Offset(0, 11), blurRadius: 36)],
            ),
            padding: EdgeInsets.all(diameter * .12),
            child: Image.asset(_asset, fit: BoxFit.contain, excludeFromSemantics: true),
          ),
          SizedBox.square(dimension: diameter + 18, child: CircularProgressIndicator(
              value: connected ? 1 : null, color: accent.withAlpha(connected ? 45 : 180),
              strokeWidth: 2)),
          Positioned(bottom: -12, child: CircleAvatar(radius: 27, backgroundColor: Colors.white,
            child: CircleAvatar(radius: 22, backgroundColor: accent, child: Icon(
              connected ? Icons.check_rounded : Icons.power_settings_new_rounded,
              color: Colors.white, size: 27)))),
        ]));
      })),
      Text(connected ? (link.traffic.failures > 0 ? 'در حال بررسی ارتباط' : 'متصل هستید')
          : stopping ? 'در حال قطع اتصال' : link.phase == Phase.reconnecting ? 'در حال اتصال مجدد' : 'در حال اتصال',
          style: TextStyle(fontWeight: _bold, color: accent, fontSize: 18)),
      const SizedBox(height: 12),
      Container(
        decoration: BoxDecoration(color: _soft, borderRadius: BorderRadius.circular(13),
            border: Border.all(color: const Color(0xffcedcff))),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        child: Row(children: [
          if (pool != null) Text(poolFlag(pool), style: const TextStyle(fontSize: 25,
              fontFamily: 'Apple Color Emoji')),
          const SizedBox(width: 10),
          Expanded(child: Text(pool == null ? 'انتخاب هوشمند' : poolLabel(pool),
              style: const TextStyle(color: navy, fontWeight: _bold, fontSize: 15),
              maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (pool != null && catalog.latency(pool) != null)
            Text('${faDigits(catalog.latency(pool)!)} ms', textDirection: TextDirection.ltr,
                style: const TextStyle(color: blue, fontWeight: _bold)),
        ]),
      ),
      const SizedBox(height: 12),
      Container(
        decoration: BoxDecoration(color: Colors.white,
            border: Border.all(color: _line), borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Column(children: [
          for (final (title, value, icon) in details)
            Padding(padding: const EdgeInsets.symmetric(vertical: 7), child: Row(children: [
              Icon(icon, size: 16, color: _muted),
              const SizedBox(width: 8),
              Expanded(child: Text(title, style: const TextStyle(fontSize: 13, color: _muted))),
              Text(value, style: const TextStyle(fontWeight: _bold, color: navy)),
            ])),
        ]),
      ),
      if (connected && link.sharing != null)
        TextButton.icon(icon: const Icon(Icons.wifi_tethering, size: 18),
          onPressed: () => showSharing(context, link), label: Text(link.sharing!.hotspot
            ? 'بررسی ترافیک هات‌اسپات' : 'نمایش اطلاعات اشتراک پروکسی'))
      else const SizedBox(height: 18),
      _Notice(widget.notice ?? link.message),
      _Action(stopping ? 'در حال قطع اتصال' : connected ? 'قطع اتصال' : 'لغو اتصال',
          Icons.power_settings_new_rounded, stopping ? null : link.stop,
          color: _red, busy: stopping),
    ]);
  }

  @override
  Widget build(BuildContext context) => _Frame(AnimatedBuilder(
    animation: Listenable.merge([link, catalog]),
    builder: (_, child) => Column(children: [
      _header(),
      const SizedBox(height: 12),
      Expanded(child: link.phase == Phase.idle ? _chooser() : _status()),
    ]),
  ));
}
