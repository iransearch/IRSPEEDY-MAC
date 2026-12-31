import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'appearance.dart';
import 'catalog.dart';
import 'insights.dart';

const _channel = MethodChannel('com.irspeedy.client.mac/usage');

// The Windows drawer uses cubic ease-out on the remaining distance in
// either direction. A second click can reverse it without a position jump.
class _SlideEase extends Curve {
  const _SlideEase();
  @override
  double transformInternal(double t) => 1 - (1 - t) * (1 - t) * (1 - t);
}

/// This engine receives only the local usage snapshot. It never creates a
/// session, loads credentials, starts the core or opens a network connection.
class TrafficWindow extends StatefulWidget {
  const TrafficWindow({super.key});
  @override
  State<TrafficWindow> createState() => _TrafficWindowState();
}

class _TrafficWindowState extends State<TrafficWindow> with SingleTickerProviderStateMixin {
  final panel = GlobalKey<_TrafficPanelState>();
  late final motion = AnimationController(vsync: this, duration: const Duration(milliseconds: 280),
      reverseDuration: const Duration(milliseconds: 240));
  MethodCall? pending;
  int? since;
  ThemeMode theme = ThemeMode.system;
  Map<String, Bytes> rows = const {};
  String status = 'در انتظار آمار';
  String? previous;
  bool shown = false;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler(_handle);
    unawaited(_channel.invokeMethod<void>('ready'));
  }

  Future<void> _handle(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'update':
        if (motion.isAnimating) {
          pending = call;
          return;
        }
        final data = call.arguments as Map;
        final started = data['since'] as int?;
        final mode = ThemeMode.values.where((e) => e.name == data['theme']).firstOrNull ?? ThemeMode.system;
        final snapshot = data['rows'] as String;
        if (previous == snapshot && since == started && status == data['status'] && theme == mode) return;
        final usage = AppUsage();
        if (!usage.read(snapshot, restoring: true)) return;
        setState(() {
          rows = usage.totals;
          since = started;
          previous = snapshot;
          status = data['status'] as String;
          theme = mode;
        });
      case 'show':
        shown = true;
        try {
          await motion.animateTo(1, curve: const _SlideEase()).orCancel;
        } on TickerCanceled { return; }
        final latest = pending;
        pending = null;
        if (mounted && shown && latest != null) await _handle(latest);
      case 'escape':
        if (panel.currentState?.dismissConfirmation() == true) return;
        await _channel.invokeMethod<void>('close');
      case 'hide':
        shown = false;
        pending = null;
        panel.currentState?.dismissConfirmation();
        if (call.arguments == true) {
          motion.value = 0;
        } else {
          try {
            await motion.animateBack(0, curve: const _SlideEase()).orCancel;
          } on TickerCanceled { return; }
        }
        if (mounted && !shown) await _channel.invokeMethod<void>('hidden');
    }
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false, color: Colors.transparent,
    locale: const Locale('fa'), supportedLocales: const [Locale('fa')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    themeMode: theme, theme: desktopTheme(Brightness.light), darkTheme: desktopTheme(Brightness.dark),
    home: LayoutBuilder(builder: (_, bounds) {
      if (bounds.maxWidth <= 0 || bounds.maxHeight <= 0) return const SizedBox.shrink();
      final height = (bounds.maxHeight * 440 / bounds.maxWidth).clamp(280.0, 900.0).toDouble();
      return ClipRect(child: SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero)
            .animate(motion),
        child: AnimatedBuilder(animation: motion, builder: (_, child) =>
          IgnorePointer(ignoring: !motion.isCompleted, child: child),
          child: FittedBox(child: SizedBox(width: 440, height: height,
          child: Padding(padding: const EdgeInsets.all(8), child: TrafficPanel(
            key: panel, totals: rows, status: status, since: since,
            onReset: () async => await _channel.invokeMethod<bool>('reset') == true,
          ))))),
      ));
    }),
  );
}

String trafficAmount(int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB', 'EiB'];
  var index = 0;
  var value = bytes.toDouble();
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index++;
  }
  final number = value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  return '$number ${units[index]}';
}

enum _Column {
  name('برنامه'), down('دانلود'), up('آپلود'), total('مجموع');
  const _Column(this.title);
  final String title;
  int amount(Bytes b) => switch (this) {
    _Column.up => b.up, _Column.down => b.down,
    _Column.total => b.up + b.down, _Column.name => 0,
  };
}

String _name(String id) => switch (id) {
  '__other__' => 'سایر برنامه‌ها', '__shared__' => 'دستگاه‌های مشترک', _ => id,
};

class TrafficPanel extends StatefulWidget {
  const TrafficPanel({super.key, required this.totals, required this.status, required this.onReset, this.since});
  final int? since;
  final Map<String, Bytes> totals;
  final String status;
  final Future<bool> Function() onReset;
  @override
  State<TrafficPanel> createState() => _TrafficPanelState();
}

class _TrafficPanelState extends State<TrafficPanel> {
  final scroll = ScrollController();
  _Column sort = _Column.total;
  bool ascending = false, confirming = false, resetting = false, failed = false;
  String? selection;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(TrafficPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.totals.containsKey(selection)) selection = null;
  }

  bool dismissConfirmation() {
    if (!confirming) return false;
    if (!resetting) setState(() => confirming = false);
    return true;
  }

  Future<void> _reset() async {
    if (resetting) return;
    setState(() { resetting = true; failed = false; });
    var ok = false;
    try { ok = await widget.onReset(); } catch (_) {}
    if (!mounted) return;
    setState(() {
      resetting = false;
      confirming = failed = !ok;
      if (ok) selection = null;
    });
  }

  void _sort(_Column column) {
    setState(() {
      ascending = column == sort ? !ascending : column == _Column.name;
      sort = column;
    });
  }

  int _compare(MapEntry<String, Bytes> a, MapEntry<String, Bytes> b) {
    final byName = _name(a.key).toLowerCase().compareTo(_name(b.key).toLowerCase());
    final order = sort == _Column.name ? byName :
        sort.amount(a.value).compareTo(sort.amount(b.value));
    if (order == 0) return byName != 0 ? byName : a.key.compareTo(b.key);
    return ascending ? order : -order;
  }

  Widget _button({required Widget child, required VoidCallback? tap, String? tooltip, bool autofocus = false}) {
    final colors = Theme.of(context).colorScheme;
    final button = OutlinedButton(
      onPressed: tap, autofocus: autofocus,
      style: OutlinedButton.styleFrom(
        backgroundColor: colors.primaryContainer, foregroundColor: colors.primary,
        side: BorderSide(color: colors.primary.withValues(alpha: .28)),
        minimumSize: const Size.square(30), tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        padding: tooltip == null ? const EdgeInsets.symmetric(horizontal: 14, vertical: 9) : EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
      child: child,
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }

  Widget _summary(Bytes total) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      decoration: BoxDecoration(color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: BorderRadius.circular(12)),
      child: IntrinsicHeight(child: Row(children: [
        for (final column in [_Column.down, _Column.up, _Column.total]) ...[
          if (column != _Column.down) const VerticalDivider(width: 1),
          Expanded(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(column.title, style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant)),
            const SizedBox(height: 1),
            FittedBox(fit: BoxFit.scaleDown, child: Text.rich(
              TextSpan(children: [
                TextSpan(text: trafficAmount(column.amount(total)).split(' ').first),
                TextSpan(text: ' ${trafficAmount(column.amount(total)).split(' ').last}',
                    style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11, fontWeight: FontWeight.w400)),
              ]), key: ValueKey('summary-${column.name}'), maxLines: 1,
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold))),
          ])),
        ]
      ])),
    );
  }

  Widget _row([MapEntry<String, Bytes>? row]) {
    final colors = Theme.of(context).colorScheme;
    final title = row == null ? '' : _name(row.key);
    final selected = row != null && selection == row.key;
    final cells = Row(textDirection: TextDirection.ltr, children: [
      for (final column in _Column.values)
        Expanded(flex: column == _Column.name ? 13 : 10,
          child: row == null
            ? InkWell(key: ValueKey('sort-${column.name}'), onTap: () => _sort(column),
                child: Center(child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(column.title, style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11)),
                  if (column == sort) Padding(padding: const EdgeInsets.only(right: 4),
                    child: Icon(ascending ? Icons.arrow_upward : Icons.arrow_downward,
                      size: 12, color: colors.onSurfaceVariant)),
                ])))
            : Padding(padding: const EdgeInsets.symmetric(horizontal: 3),
                child: column == _Column.name
                  ? Tooltip(message: title, child: Text(title, textAlign: TextAlign.center,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)))
                  : FittedBox(fit: BoxFit.scaleDown, child: Text(trafficAmount(column.amount(row.value)),
                      maxLines: 1, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12))))),
    ]);
    return Container(height: row == null ? 34 : 36,
      decoration: BoxDecoration(border: Border(bottom: BorderSide(
        color: colors.outlineVariant.withValues(alpha: row == null ? 1 : .58)))),
      child: row == null ? cells : Semantics(selected: selected,
        child: Material(color: selected ? colors.primaryContainer : Colors.transparent,
          child: InkWell(key: ValueKey('traffic-${row.key}'), child: cells,
            onTap: () => setState(() => selection = row.key)))),
    );
  }

  Widget _confirm() {
    final colors = Theme.of(context).colorScheme;
    return Positioned.fill(child: Material(
      color: colors.surface.withValues(alpha: .97),
      child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(22),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('آمار مصرف صفر شود؟', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          const Text('مصرف ذخیره‌شدهٔ همهٔ برنامه‌ها پاک می‌شود و شمارش از همین لحظه ادامه پیدا می‌کند.',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 12)),
          const SizedBox(height: 18),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            _button(child: Text(resetting ? 'در حال ریست…' : 'ریست آمار'), tap: resetting ? null : _reset),
            const SizedBox(width: 10),
            _button(child: const Text('انصراف'), autofocus: true, tap: resetting ? null : dismissConfirmation),
          ]),
          if (failed) Padding(padding: const EdgeInsets.only(top: 12),
            child: Text('ریست انجام نشد. آمار قبلی حفظ شده است. دوباره تلاش کنید.',
              textAlign: TextAlign.center, style: TextStyle(color: colors.error, fontSize: 11))),
        ]))),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final started = widget.since == null ? null : DateTime.fromMillisecondsSinceEpoch(widget.since!);
    final locale = MaterialLocalizations.of(context);
    final rows = widget.totals.entries.toList()..sort(_compare);
    int down = 0, up = 0;
    for (final row in rows) {
      down += row.value.down;
      up += row.value.up;
    }
    final theme = Theme.of(context), colors = theme.colorScheme;
    final muted = TextStyle(fontSize: 11, color: colors.onSurfaceVariant);
    return Material(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant)),
      clipBehavior: Clip.antiAlias, color: colors.surface,
      child: Stack(children: [
        ExcludeFocus(excluding: confirming, child: ExcludeSemantics(excluding: confirming, child: Column(children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 10), child: Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('مصرف برنامه‌ها', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
              const SizedBox(height: 2),
              Tooltip(
                message: started == null ? '' : 'شروع ثبت  ${locale.formatShortDate(started)}  '
                    '${locale.formatTimeOfDay(TimeOfDay.fromDateTime(started))}',
                child: Text('مصرف ثبت‌شده از آخرین ریست', style: muted)),
            ])),
            _button(tooltip: 'ریست آمار مصرف', child: const Icon(Icons.refresh_rounded, size: 17),
                tap: rows.isEmpty ? null : () => setState(() { confirming = true; failed = false; })),
          ])),
          Tooltip(message: 'مجموع مصرف برنامه‌هایی که از IRSPEEDY عبور کرده‌اند',
            child: _summary((up: up, down: down))),
          Expanded(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(children: [
              _row(),
              Expanded(child: rows.isEmpty ? Align(alignment: Alignment.topCenter,
                child: Padding(padding: const EdgeInsets.only(top: 14),
                  child: Text('هنوز مصرفی ثبت نشده است', style: muted.copyWith(fontSize: 12))))
                : ScrollConfiguration(behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                    child: RawScrollbar(controller: scroll, thickness: 6, radius: const Radius.circular(3),
                      timeToFade: const Duration(milliseconds: 650), fadeDuration: const Duration(milliseconds: 250),
                      thumbColor: colors.outline, scrollbarOrientation: ScrollbarOrientation.right,
                      child: ListView.builder(controller: scroll, itemExtent: 36, itemCount: rows.length,
                        itemBuilder: (_, index) => _row(rows[index]))))),
            ]))),
          Container(height: 38, padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(color: theme.scaffoldBackgroundColor,
                border: Border(top: BorderSide(color: colors.outlineVariant))),
            child: Row(children: [
              Text('${faDigits(rows.length)} برنامه', style: muted),
              const SizedBox(width: 10),
              Expanded(child: Tooltip(message: widget.status, child: Text(widget.status, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: muted.copyWith(fontSize: 10), textAlign: TextAlign.end))),
              const SizedBox(width: 5),
              Container(width: 5, height: 5, decoration: BoxDecoration(shape: BoxShape.circle,
                color: widget.status == 'ثبت مصرف فعال است' ? const Color(0xff17a366) : colors.outline)),
            ])),
        ]))),
        if (confirming) _confirm(),
      ]),
    );
  }
}
