import 'package:flutter/material.dart';

import 'catalog.dart';
import 'connection.dart';
import 'policy.dart';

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
  const NetworkSettings({super.key, required this.link});
  final Connection link;
  @override
  State<NetworkSettings> createState() => _NetworkSettingsState();
}

class _NetworkSettingsState extends State<NetworkSettings> {
  late final initial = widget.link.preferences;
  late final apps = initial.apps.toSet(), filters = initial.shield.toSet();
  late final vpn = TextEditingController(text: initial.vpn.join('\n'));
  late final direct = TextEditingController(text: initial.direct.join('\n'));
  late final port = TextEditingController(text: (widget.link.sharing?.port ?? 10888).toString());
  late bool split = initial.split, gaming = initial.gaming, smart = initial.smart, reconnect = initial.reconnect;
  late ShareKind kind = widget.link.sharing == null ? ShareKind.off :
      widget.link.sharing!.hotspot ? ShareKind.hotspot : ShareKind.lan;
  late LocalNetwork? network = widget.link.sharing?.network;
  List<LocalNetwork> choices = [];
  String? notice;
  bool busy = false, loading = false;
  int revision = 0;

  @override
  void initState() {
    super.initState();
    if (kind != ShareKind.off) _refresh();
  }

  @override
  void dispose() {
    vpn.dispose();
    direct.dispose();
    port.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final id = ++revision;
    setState(() { loading = true; notice = null; });
    try {
      final all = await LocalNetwork.available();
      if (!mounted || id != revision) return;
      choices = all.where((n) => kind == ShareKind.lan || n.bridge).toList();
      network = choices.where((n) => n.address == network?.address && n.name == network?.name).firstOrNull;
    } catch (_) {
      choices = [];
      network = null;
    } finally {
      if (mounted && id == revision) setState(() => loading = false);
    }
  }

  Future<void> _pickApps() async {
    final picked = await Navigator.push<Set<String>>(context,
        MaterialPageRoute(builder: (_) => _AppPicker(apps)));
    if (picked == null || !mounted) return;
    setState(() {
      apps..clear()..addAll(picked);
      notice = null;
    });
  }

  Future<void> _save() async {
    if (busy) return;
    setState(() { busy = true; notice = null; });
    try {
      if (split && apps.isEmpty) throw const FormatException('حداقل یک برنامه را انتخاب کنید.');
      final bypass = parseDestinations(direct.text), protected = parseDestinations(vpn.text);
      if (bypass.any(protected.contains)) {
        throw const FormatException('یک مقصد در هر دو فهرست ثبت شده است.');
      }
      Sharing? next;
      if (kind != ShareKind.off) {
        final selected = network;
        if (selected == null || !await selected.present()) {
          throw const FormatException('شبکهٔ اشتراک را انتخاب کنید.');
        }
        final number = kind == ShareKind.lan ? int.tryParse(port.text) : 10888;
        if (number == null || number < 1024 || number > 65535) {
          throw const FormatException('درگاه باید بین ۱۰۲۴ و ۶۵۵۳۵ باشد.');
        }
        next = Sharing(selected, hotspot: kind == ShareKind.hotspot, port: number);
      }
      if (!mounted) return;
      await widget.link.configure(RoutePreferences(apps: apps.toList(), split: split, gaming: gaming,
        direct: bypass, vpn: protected, shield: filters.toList(), smart: smart, reconnect: reconnect), next);
      if (mounted) Navigator.pop(context, true);
    } on FormatException catch (error) {
      notice = error.message.isEmpty ? 'نام دامنه یا نشانی شبکه را بررسی کنید.' : error.message;
    } catch (_) {
      notice = 'تنظیمات ذخیره نشد. دوباره تلاش کنید.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _group(List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Material(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xffdce4f2))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    ),
  );

  Widget _toggle(String title, String hint, bool value, ValueChanged<bool> action) =>
      SwitchListTile.adaptive(title: Text(title), subtitle: Text(hint, style: const TextStyle(fontSize: 12)),
        value: value, onChanged: busy ? null : (v) => setState(() { action(v); notice = null; }));

  Widget _destinations(TextEditingController field, String label, {bool enabled = true}) => TextField(
      controller: field, enabled: enabled, minLines: 2, maxLines: 5, maxLength: 65536,
      textDirection: TextDirection.ltr, autocorrect: false, enableSuggestions: false,
      decoration: InputDecoration(labelText: label, counterText: '', hintText: 'example.com\n192.0.2.0/24'));

  Widget _sharing() => _group([
    ListTile(leading: const Icon(Icons.wifi_tethering), title: const Text('اشتراک اتصال'),
      subtitle: const Text('فقط برای اتصال بعدی و در شبکهٔ مورد اعتماد', style: TextStyle(fontSize: 12))),
    Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: SegmentedButton<ShareKind>(
        segments: const [
          ButtonSegment(value: ShareKind.off, label: Text('خاموش')),
          ButtonSegment(value: ShareKind.lan, label: Text('پروکسی')),
          ButtonSegment(value: ShareKind.hotspot, label: Text('هات‌اسپات')),
        ],
        showSelectedIcon: false, selected: {kind}, onSelectionChanged: (value) {
          setState(() { kind = value.single; network = null; choices = []; notice = null; });
          if (kind != ShareKind.off) _refresh();
        })),
    if (kind != ShareKind.off) Padding(padding: const EdgeInsets.fromLTRB(15, 0, 15, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (kind == ShareKind.hotspot) ...[
          const Text('اشتراک اینترنت را در تنظیمات مک روشن کنید و سپس شبکه را به‌روز کنید. '
              'مسیر اتصال دستگاه دوم را با بررسی نشانی اینترنتی آن بسنجید. پس از قطع اتصال، اشتراک مک ممکن است همچنان روشن بماند.'),
          TextButton.icon(icon: const Icon(Icons.open_in_new), label: const Text('تنظیمات اشتراک مک'),
            onPressed: () async {
              try {
                if (await control.invokeMethod<bool>('sharingSettings') == true) return;
              } catch (_) {}
              if (mounted) setState(() => notice = 'در تنظیمات مک، بخش عمومی و سپس اشتراک‌گذاری را باز کنید.');
            }),
        ] else ...[
          const Text('اطلاعات ورود پس از اتصال نشان داده می‌شود. از اشتراک پروکسی در شبکهٔ عمومی خودداری کنید.'),
          const SizedBox(height: 12),
          TextField(controller: port, textDirection: TextDirection.ltr, keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'درگاه')),
        ],
        Row(children: [
          const Expanded(child: Text('شبکهٔ اشتراک')),
          IconButton(onPressed: loading ? null : _refresh, icon: const Icon(Icons.refresh), tooltip: 'به‌روزرسانی شبکه‌ها'),
        ]),
        if (loading) const LinearProgressIndicator()
        else if (choices.isEmpty) const Text('شبکهٔ مناسب پیدا نشد.')
        else for (final n in choices)
          ListTile(contentPadding: EdgeInsets.zero,
            leading: Icon(network == n ? Icons.radio_button_checked : Icons.radio_button_unchecked),
            title: Text(n.address, textDirection: TextDirection.ltr), subtitle: Text(n.name, textDirection: TextDirection.ltr),
            onTap: () => setState(() => network = n)),
      ])),
  ]);

  @override
  Widget build(BuildContext context) => PopScope(canPop: !busy, child: Scaffold(
    appBar: AppBar(title: const Text('تنظیمات اتصال')),
    body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 620),
      child: Column(children: [
        Expanded(child: AbsorbPointer(absorbing: busy, child: ListView(padding: const EdgeInsets.all(14), children: [
          _group([
            _toggle('اتصال مجدد خودکار', 'در صورت قطع ارتباط، دوباره تلاش می‌کنیم. هنگام اشتراک غیرفعال است.',
                reconnect, (v) => reconnect = v),
            _toggle('انتخاب برنامه‌ها', 'برنامه‌های انتخابی و ناشناس از اتصال امن استفاده می‌کنند. آی‌پی هوشمند و مقصدهای همیشه امن اولویت دارند.',
                split, (v) { split = v; if (v) gaming = false; }),
            if (split) ListTile(title: Text('انتخاب برنامه‌ها  ·  ' + faDigits(apps.length)),
                leading: const Icon(Icons.apps), trailing: const Icon(Icons.chevron_left),
                onTap: _pickApps),
            _toggle('حالت بازی', 'به‌جز مقصدهای محافظت‌شده، ارتباط مستقیم است. انتخاب برنامه‌ها خاموش می‌شود.',
                gaming, (v) { gaming = v; if (v) split = false; }),
            _toggle('آی‌پی هوشمند', widget.link.aiLinks.isEmpty
                ? 'سرور اختصاصی در دسترس نیست. با فعال‌سازی، دسترسی به سرویس‌های مربوط محدود می‌شود.'
                : 'اتصال جداگانه برای سرویس‌های هوش مصنوعی', smart, (v) => smart = v),
          ]),
          _group([ExpansionTile(leading: const Icon(Icons.shield_outlined), title: const Text('سپر اسپیدی'),
            subtitle: Text(filters.isEmpty ? 'خاموش' : faDigits(filters.length) + ' دسته مسدود می‌شود'),
            children: [for (final entry in shieldOptions.entries)
              CheckboxListTile(title: Text(entry.value), value: filters.contains(entry.key),
                onChanged: (value) => setState(() {
                  if (value == true) { filters.add(entry.key); } else { filters.remove(entry.key); }
                }))])]),
          _group([ExpansionTile(leading: const Icon(Icons.route_outlined), title: const Text('مسیر سایت‌ها و نشانی‌ها'),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14), children: [
              const Text('در هر سطر یک دامنه یا نشانی وارد کنید. دامنه شامل زیردامنه‌ها نیز می‌شود.'),
              const SizedBox(height: 14),
              _destinations(vpn, 'همیشه در اتصال امن'),
              const SizedBox(height: 14),
              _destinations(direct, 'اتصال مستقیم', enabled: !split),
              if (split) const Text('با انتخاب برنامه‌ها، فهرست مستقیم اعمال نمی‌شود.'),
            ])]),
          _sharing(),
        ]))),
        if (notice != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child:
          Text(notice!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        Padding(padding: const EdgeInsets.all(14), child: SizedBox(width: double.infinity,
          child: FilledButton(onPressed: busy || loading ? null : _save, child: const Text('ذخیره تنظیمات')))),
      ]))),
  ));
}

class _AppPicker extends StatefulWidget {
  const _AppPicker(this.selected);
  final Set<String> selected;
  @override
  State<_AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<_AppPicker> {
  late final selected = {...widget.selected};
  late final paths = {...widget.selected};
  String search = '';
  String? error;
  bool loading = false;

  @override
  void initState() {
    super.initState();
    _load(false);
  }

  Future<void> _load(bool custom) async {
    setState(() { loading = true; error = null; });
    try {
      final results = await control.invokeListMethod<String>(custom ? 'pickApps' : 'applications');
      if (!mounted || results == null) return;
      for (final path in results.where(validBundle)) {
        paths.add(path);
        if (custom && selected.length < 128) selected.add(path);
      }
    } catch (_) {
      error = 'خواندن فهرست برنامه‌ها انجام نشد.';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  String _name(String path) => path.split('/').last.replaceFirst(RegExp(r'\.app$'), '');

  @override
  Widget build(BuildContext context) {
    final visible = paths.where((p) => _name(p).toLowerCase().contains(search)).toList()
      ..sort((a, b) => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()));
    return Scaffold(
      appBar: AppBar(title: const Text('انتخاب برنامه‌ها'), actions: [
        IconButton(onPressed: loading ? null : () => _load(true), icon: const Icon(Icons.add), tooltip: 'افزودن از مک'),
      ]),
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(14), child: TextField(
          onChanged: (v) => setState(() => search = v.trim().toLowerCase()),
          decoration: const InputDecoration(hintText: 'جستجوی برنامه', prefixIcon: Icon(Icons.search)))),
        if (loading) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        Expanded(child: ListView.builder(itemCount: visible.length, itemBuilder: (_, i) {
          final path = visible[i];
          return CheckboxListTile(value: selected.contains(path),
            title: Text(_name(path), textDirection: TextDirection.ltr),
            subtitle: Text(path, maxLines: 1, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr),
            onChanged: (v) => setState(() {
              if (v != true) {
                selected.remove(path);
              } else if (selected.length < 128) {
                selected.add(path);
              } else {
                error = 'حداکثر ۱۲۸ برنامه انتخاب کنید.';
              }
            }));
        })),
        Padding(padding: const EdgeInsets.all(14), child: SizedBox(width: double.infinity, child: FilledButton(
          onPressed: () => Navigator.pop(context, selected), child: Text('تأیید  ·  ' + faDigits(selected.length))))),
      ]));
  }
}

Future<void> showSharing(BuildContext context, Connection link) async {
  final share = link.sharing;
  if (share == null || link.phase != Phase.connected) return;
  await showDialog<void>(context: context, builder: (context) => AnimatedBuilder(animation: link,
    builder: (_, child) => AlertDialog(
      title: Text(share.hotspot ? 'هات‌اسپات مک' : 'اشتراک پروکسی'),
      content: SingleChildScrollView(child: link.sharing != share || link.phase != Phase.connected
        ? const Text('اشتراک متوقف شد.')
        : share.hotspot
          ? Text(link.traffic.hotspotFlows == 0
              ? 'هنوز ترافیکی از شبکهٔ اشتراک در اتصال امن دیده نشده است. نشانی اینترنتی دستگاه دوم را بررسی کنید.'
              : 'تعداد ارتباط‌های مشاهده‌شده در اتصال امن  ' + faDigits(link.traffic.hotspotFlows) +
                  '\nمسیر و نشانی اینترنتی دستگاه دوم را هم بررسی کنید.')
          : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('روی دستگاه دوم از این اطلاعات استفاده کنید. رمز فقط برای همین اتصال معتبر است.'),
              const SizedBox(height: 12),
              for (final row in [('نشانی', share.network.address), ('درگاه', share.port.toString()),
                  ('نام کاربری', Sharing.user), ('رمز', share.password)]) ...[
                Text(row.$1, style: const TextStyle(color: Colors.blueGrey, fontSize: 12)),
                SelectableText(row.$2, textDirection: TextDirection.ltr),
                const SizedBox(height: 6),
              ],
            ])),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('بستن'))],
    )));
}
