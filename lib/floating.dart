import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'appearance.dart';
import 'catalog.dart';
import 'flags.dart';

const _pipe = MethodChannel('com.irspeedy.client.mac/floating');

enum _Page { compact, bubble, servers, options }

/// Secondary engine. The dashboard owns the account, network and counters.
/// No timers or probes run in this window.
class FloatingWindow extends StatefulWidget {
  const FloatingWindow({super.key});
  @override
  State<FloatingWindow> createState() => _FloatingWindowState();
}

class _FloatingWindowState extends State<FloatingWindow> {
  final search = TextEditingController();
  Map data = const {};
  _Page page = _Page.compact;
  bool dark = true, pin = false, ready = false;
  int size = 100, opacity = 82;
  String? warning;
  Color get ink => dark ? const Color(0xfff5f7ff) : const Color(0xff17253e);
  Color get muted => dark ? const Color(0xffb4bfd7) : const Color(0xff536581);
  Color get mint => dark ? const Color(0xff42e2ad) : const Color(0xff078b65);
  Color get violet => dark ? const Color(0xffc3a6ff) : const Color(0xff8050c9);
  Color get line => ink.withAlpha(30);
  bool get bubble => page == _Page.bubble;
  String get phase => data['phase'] as String? ?? 'idle';
  bool get connected => phase == 'connected';
  bool get canSwitch => data['phase'] == 'idle' && data['change'] == true;
  bool get busy => phase == 'starting' || phase == 'stopping';
  Color get status => connected ? mint : busy ? const Color(0xffeaae41) : muted;
  String get state => switch (phase) {
    'connected' => 'متصل', 'starting' => 'در حال اتصال', 'stopping' => 'در حال قطع',
    _ => data['online'] == false ? 'در انتظار اینترنت' : 'قطع',
  };

  @override
  void initState() {
    super.initState();
    _pipe.setMethodCallHandler((call) async {
      if (mounted && call.method == 'update' && call.arguments is Map) {
        setState(() {
          final next = call.arguments as Map;
          if (next['phase'] != phase) warning = null;
          data = next;
        });
      }
      return null;
    });
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    final initial = await _pipe.invokeMapMethod<String, dynamic>('ready');
    if (!mounted || initial == null) return;
    final options = initial['options'] as Map;
    setState(() {
      if (data.isEmpty) data = initial['data'] as Map;
      dark = options['dark'] as bool? ?? data['theme'] != 'light';
      pin = options['pin'] == true;
      size = (options['size'] as int? ?? 100).clamp(85, 120).toInt();
      opacity = (options['opacity'] as int? ?? 82).clamp(40, 100).toInt();
      ready = true;
    });
    _layout();
  }

  @override
  void dispose() {
    _pipe.setMethodCallHandler(null);
    search.dispose();
    super.dispose();
  }

  void _layout() {
    unawaited(_pipe.invokeMethod<void>('layout', {
      'page': page.name, 'size': size, 'opacity': opacity, 'pin': pin, 'dark': dark,
    }));
  }

  void _change(VoidCallback update) {
    setState(update);
    _layout();
  }

  void _show(_Page next) {
    if (page == next) next = _Page.compact;
    if (page == _Page.servers || next == _Page.servers) {
      search.clear();
      unawaited(_pipe.invokeMethod<bool>('picker', next == _Page.servers));
    }
    _change(() { page = next; warning = null; });
  }

  Future<void> _action(String name, Object value) async {
    final origin = page;
    final ok = await _pipe.invokeMethod<bool>(name, value);
    if (!mounted || page != origin) return;
    if (ok != true) {
      setState(() => warning = 'ابتدا وضعیت برنامه را بررسی کنید');
    } else if (name == 'select' || name == 'mode') {
      _show(_Page.compact);
    }
  }

  void _drag(DragStartDetails _) => unawaited(_pipe.invokeMethod<void>('drag'));

  @override
  Widget build(BuildContext context) {
    if (!ready) return const SizedBox.shrink();
    final height = bubble ? 76.0 : page == _Page.compact ? 148.0 : 346.0;
    return MaterialApp(
      debugShowCheckedModeBanner: false, color: Colors.transparent,
      locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: desktopTheme(dark ? Brightness.dark : Brightness.light),
      home: FittedBox(fit: BoxFit.fill, child: SizedBox(width: bubble ? 76 : 280, height: height,
        child: Material(type: MaterialType.transparency, child: DecoratedBox(
          decoration: BoxDecoration(
            color: (dark ? const Color(0xff141e33) : const Color(0xfff6faff))
                .withAlpha((opacity * 2.55).round()),
            borderRadius: BorderRadius.circular(bubble ? 38 : 24),
            border: Border.all(color: Colors.white.withAlpha(dark ? 62 : 228))),
          child: bubble ? _bubble() : Padding(
            padding: const EdgeInsets.fromLTRB(15, 11, 15, 13),
            child: Column(children: [
              _header(),
              Expanded(child: switch (page) {
                _Page.servers => _servers(),
                _Page.options => _options(),
                _ => _compact(),
              }),
            ]),
          ),
        )),
      )),
    );
  }

  Widget _icon(String label, IconData icon, VoidCallback action, {bool active = false}) =>
    IconButton(tooltip: label, onPressed: action,
      style: IconButton.styleFrom(minimumSize: Size.zero, fixedSize: const Size.square(25),
        padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      icon: Icon(icon, size: 16, color: active ? const Color(0xff689df6) : muted));

  Widget _dot({double diameter = 6}) => Container(width: diameter, height: diameter,
    decoration: BoxDecoration(shape: BoxShape.circle, color: status, boxShadow: [
      BoxShadow(color: status.withAlpha(95), blurRadius: 8),
    ]));

  Widget _header() {
    final elapsed = Duration(seconds: data['seconds'] as int? ?? 0);
    final timer = [elapsed.inHours, elapsed.inMinutes % 60, elapsed.inSeconds % 60]
        .map((n) => n.toString().padLeft(2, '0')).join(':');
    return SizedBox(height: 25, child: Row(textDirection: TextDirection.ltr, children: [
      _icon('جمع کردن ویجت', Icons.remove, () => _show(_Page.bubble)),
      _icon('روی پنجره‌ها', pin ? Icons.push_pin : Icons.push_pin_outlined,
          () => _change(() => pin = !pin), active: pin),
      _icon('تنظیمات ویجت', Icons.tune_rounded, () => _show(_Page.options)),
      Expanded(child: MouseRegion(cursor: SystemMouseCursors.grab,
        child: GestureDetector(key: const ValueKey('widget-drag'), onPanStart: _drag,
          behavior: HitTestBehavior.opaque, child: Center(child: Container(
            width: 26, height: 4, decoration: BoxDecoration(color: ink.withAlpha(64),
              borderRadius: BorderRadius.circular(4))))))),
      SizedBox(width: 75, child: Tooltip(message: state, child: Row(children: [
        _dot(), const SizedBox(width: 6),
        Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight,
          child: Text(faDigits(timer), textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 12, color: muted,
              fontFeatures: const [FontFeature.tabularFigures()])))),
      ]))),
    ]));
  }

  Widget _bubble() => Semantics(button: true, label: 'باز کردن ویجت، $state',
    child: MouseRegion(cursor: SystemMouseCursors.click,
      child: GestureDetector(key: const ValueKey('widget-bubble'), behavior: HitTestBehavior.opaque,
        onPanStart: _drag, onTap: () => _show(_Page.compact),
        child: Stack(alignment: Alignment.center, children: [
          Positioned.fill(child: Container(margin: const EdgeInsets.all(4),
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: status.withAlpha(140), width: 1.5)))),
          Image.asset('branding/AppIcon.png', width: 47, height: 54, filterQuality: FilterQuality.high),
          Positioned(right: 6, bottom: 7, child: Container(padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(shape: BoxShape.circle, color: dark ? const Color(0xff22314a) : Colors.white),
            child: _dot(diameter: 10))),
        ]))));

  Widget _power() {
    final enabled = data['power'] == true;
    final label = connected ? 'قطع اتصال' : busy ? 'لغو اتصال' : 'اتصال';
    final colors = busy ? const [Color(0xffffe49c), Color(0xfff4a938)] : connected
        ? const [Color(0xff65f6c6), Color(0xff27d59d), Color(0xff0ab986)]
        : const [Color(0xff81b3ff), Color(0xff3866e2)];
    return Tooltip(message: label, child: Opacity(opacity: enabled || busy ? 1 : .45,
      child: DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle,
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: colors),
        boxShadow: [BoxShadow(color: colors.first.withAlpha(54), blurRadius: 20)]),
        child: SizedBox.square(dimension: 49, child: IconButton(key: const ValueKey('widget-power'),
          onPressed: enabled ? () => _action('power', phase) : null,
          icon: busy ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(
              strokeWidth: 2, color: Color(0xff674000)))
            : Icon(Icons.power_settings_new_rounded, size: 26,
                color: connected ? const Color(0xff083b30) : Colors.white))))));
  }

  Widget _flag(Map? row, double side) {
    final code = row?['code'] as String? ?? '';
    if (code.isNotEmpty) return CountryFlag(code, size: side);
    final smart = row?['index'] == -1 || (row == null && data['smart'] == true);
    return Container(width: side, height: side, decoration: BoxDecoration(
      color: smart ? const Color(0x24ffb42c) : line, shape: BoxShape.circle),
      child: Icon(smart ? Icons.bolt_rounded : Icons.public, size: side * .65,
          color: smart ? const Color(0xffffbb32) : muted));
  }

  Widget _compact() {
    final row = data['current'] as Map?;
    final name = row?['title'] as String? ?? (data['smart'] == true ? 'انتخاب هوشمند' : 'انتخاب سرور');
    final ms = row?['ms'];
    final mode = data['mode'] == 'proxy' ? 'Proxy' : 'VPN';
    final hint = warning ?? (data['online'] == false || busy ? state : null);
    return Column(children: [
      Expanded(child: Row(children: [
        Expanded(child: InkWell(key: const ValueKey('widget-server'),
          borderRadius: BorderRadius.circular(12),
          onTap: canSwitch ? () => _show(_Page.servers) : null,
          child: Row(children: [
            _flag(row, 37), const SizedBox(width: 10),
            Expanded(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: ink, fontWeight: FontWeight.w700, fontSize: 14)),
              const SizedBox(height: 2),
              Text(hint ?? (ms == null ? mode : '$mode · $ms ms'), maxLines: 1,
                textDirection: hint == null ? TextDirection.ltr : TextDirection.rtl,
                overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: muted)),
            ])),
            if (canSwitch)
              Icon(Icons.chevron_left_rounded, textDirection: TextDirection.ltr, size: 17, color: muted)
            else
              Icon(Icons.lock_outline_rounded, size: 15, color: muted),
          ]))),
        const SizedBox(width: 12), _power(),
      ])),
      Divider(height: 1, color: line),
      const SizedBox(height: 11),
      SizedBox(height: 21, child: Row(textDirection: TextDirection.ltr, children: [
        _speed('up', violet),
        VerticalDivider(width: 20, color: line),
        _speed('down', mint),
      ])),
    ]);
  }

  Widget _speed(String field, Color tint) {
    final samples = (data[field] as List? ?? const []).cast<double>();
    final last = samples.lastOrNull;
    final value = last == null ? (connected ? '—' : '0.00') :
        last.toStringAsFixed(last >= 100 ? 1 : 2);
    return Expanded(child: Semantics(label: field == 'up' ? 'آپلود' : 'دانلود',
      child: Row(textDirection: TextDirection.ltr, children: [
        Icon(field == 'up' ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 15, color: tint),
        const SizedBox(width: 3),
        Expanded(flex: 2, child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
          child: Text.rich(TextSpan(children: [
            TextSpan(text: value, style: TextStyle(color: ink, fontSize: 14, fontWeight: FontWeight.w700)),
            TextSpan(text: ' MB/s', style: TextStyle(color: muted, fontSize: 9)),
          ]), textDirection: TextDirection.ltr))),
        const SizedBox(width: 3),
        Expanded(child: CustomPaint(size: const Size(38, 19), painter: _RatePlot(samples, tint))),
      ])));
  }

  Widget _heading(String label) => SizedBox(height: 37, child: Row(children: [
    _icon('بازگشت', Icons.arrow_forward_rounded, () => _show(_Page.compact)),
    Expanded(child: Center(child: Text(label, style: TextStyle(color: ink, fontWeight: FontWeight.w700, fontSize: 14)))),
    _icon('بستن ویجت', Icons.close_rounded, () => _pipe.invokeMethod<void>('dismiss')),
  ]));

  Widget _servers() {
    final query = faDigits(search.text.trim().toLowerCase());
    final rows = (data['rows'] as List? ?? const []).cast<Map>().where((row) =>
        faDigits('${row['title']} ${row['code']}'.toLowerCase()).contains(query)).toList();
    return Column(children: [
      _heading('انتخاب سرور'),
      SizedBox(height: 36, child: TextField(controller: search, onChanged: (_) => setState(() {}),
        style: TextStyle(color: ink, fontSize: 12), textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(hintText: 'جستجوی سرورها', isDense: true,
          fillColor: line, prefixIcon: const Icon(Icons.search_rounded, size: 18),
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9)))),
      const SizedBox(height: 6),
      if (!canSwitch || warning != null)
        Text(phase != 'idle' ? 'برای تغییر سرور، ابتدا اتصال را قطع کنید.' :
            warning ?? 'تغییر سرور اکنون در دسترس نیست', style: TextStyle(fontSize: 11, color: muted)),
      Expanded(child: rows.isEmpty ? Center(child: Text(data.containsKey('rows') ? 'سروری پیدا نشد' : '…')) :
        ListView.builder(padding: EdgeInsets.zero, itemCount: rows.length, itemBuilder: (_, i) {
          final row = rows[i], ms = row['ms'];
          final selected = data['selected'] == row['index'];
          final enabled = canSwitch && row['enabled'] == true;
          return Opacity(opacity: enabled ? 1 : .55, child: Material(
            color: selected ? const Color(0x304f8cf5) : Colors.transparent,
            borderRadius: BorderRadius.circular(11), child: InkWell(
              borderRadius: BorderRadius.circular(11),
              onTap: !enabled ? null : () => _action('select', {'index': row['index'], 'version': data['version']}),
              child: Container(height: 43, padding: const EdgeInsets.symmetric(horizontal: 9),
                child: Row(children: [
                  _flag(row, 27), const SizedBox(width: 8),
                  Expanded(child: Text(row['title'] as String, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: ink, fontSize: 12, fontWeight: FontWeight.w600))),
                  if (selected) Icon(Icons.check_rounded, size: 17, color: mint),
                  if (ms != null) ...[
                    const SizedBox(width: 6),
                    Text('$ms ms', textDirection: TextDirection.ltr,
                      style: TextStyle(color: ms < 150 ? mint : ms < 350 ? Colors.orange : Colors.redAccent, fontSize: 11)),
                  ],
                ])))));
        })),
    ]);
  }

  Widget _toggle(String label, IconData icon, bool value, VoidCallback action) =>
    InkWell(onTap: () => _change(action), child: SizedBox(height: 39, child: Row(children: [
      Icon(icon, size: 17, color: const Color(0xff74a6ff)), const SizedBox(width: 7),
      Expanded(child: Text(label, style: TextStyle(color: ink, fontSize: 12))),
      Directionality(textDirection: TextDirection.ltr, child: Transform.scale(scale: .78,
        alignment: Alignment.centerLeft, child: Switch(
          activeTrackColor: const Color(0xff20bd87), activeThumbColor: Colors.white,
          value: value, onChanged: (_) => _change(action)))),
    ])));

  Widget _range(String label, int value, int min, int max, ValueChanged<int> update) =>
    SizedBox(height: 44, child: Column(children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(label, style: TextStyle(fontSize: 12, color: muted)),
        Text('${faDigits(value)}٪', style: TextStyle(fontSize: 12, color: ink)),
      ]),
      Expanded(child: Directionality(textDirection: TextDirection.ltr, child:
        Slider(value: value.toDouble(), min: min.toDouble(), max: max.toDouble(),
          padding: const EdgeInsets.symmetric(horizontal: 4), activeColor: const Color(0xff5890ff),
          onChanged: (v) => setState(() => update(v.round())), onChangeEnd: (_) => _layout()))),
    ]));

  Widget _mode(String mode, String label, IconData icon) {
    final selected = data['mode'] == mode;
    final enabled = canSwitch && (mode != 'proxy' || data['proxy'] == true);
    return Expanded(child: Material(
      color: selected ? const Color(0xff426ad0) : Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(onTap: enabled && !selected ? () => _action('mode', mode) : null,
        child: Center(child: Opacity(opacity: enabled || selected ? 1 : .5,
          child: FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 15, color: selected ? Colors.white : muted),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: selected ? Colors.white : muted)),
          ])))))));
  }

  Widget _options() => Column(children: [
    _heading('تنظیمات ویجت'),
    Container(height: 38, padding: const EdgeInsets.all(4), margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: line),
      child: Row(children: [
        _mode('tunnel', 'وی‌پی‌ان سراسری', Icons.shield_outlined),
        _mode('proxy', 'پروکسی سیستم', Icons.dns_outlined),
      ])),
    _toggle('ظاهر تیره', Icons.dark_mode_outlined, dark, () => dark = !dark),
    Divider(height: 1, color: line),
    _toggle('ویجت روی پنجره‌ها', Icons.push_pin_outlined, pin, () => pin = !pin),
    const SizedBox(height: 6),
    _range('شفافیت پس‌زمینه', 100 - opacity, 0, 60, (v) => opacity = 100 - v),
    _range('اندازه ویجت', size, 85, 120, (v) => size = v),
    const Spacer(),
    SizedBox(width: double.infinity, height: 36, child: FilledButton(
      onPressed: () => _show(_Page.compact),
      style: FilledButton.styleFrom(minimumSize: Size.zero, backgroundColor: const Color(0xff3d6cdb),
        foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11))),
      child: Text(warning ?? 'انجام شد', style: const TextStyle(fontSize: 12)))),
  ]);
}

class _RatePlot extends CustomPainter {
  const _RatePlot(this.values, this.tint);
  final List<double> values;
  final Color tint;
  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;
    final peak = values.reduce(math.max);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * (25 - values.length + i) / 24;
      final y = size.height - 1 - (size.height - 3) * (peak == 0 ? 0.0 : values[i] / peak);
      if (i == 0) { path.moveTo(x, y); } else { path.lineTo(x, y); }
    }
    canvas.drawPath(path, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.3
      ..strokeJoin = StrokeJoin.round..color = tint);
    path.lineTo(size.width, size.height);
    path.lineTo(size.width * (25 - values.length) / 24, size.height);
    path.close();
    canvas.drawPath(path, Paint()..shader = LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [tint.withAlpha(93), tint.withAlpha(0)]).createShader(Offset.zero & size));
  }
  @override
  bool shouldRepaint(_RatePlot oldDelegate) => oldDelegate.values != values || oldDelegate.tint != tint;
}
