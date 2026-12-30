part of 'settings.dart';

class _SharingPage extends StatefulWidget {
  const _SharingPage({required this.link, required this.live, required this.mode, required this.onSave});
  final Connection link;
  final bool live;
  final Mode mode;
  final Future<void> Function(Sharing?) onSave;
  @override
  State<_SharingPage> createState() => _SharingPageState();
}

class _SharingPageState extends State<_SharingPage> {
  late final original = widget.link.sharing;
  late final port = TextEditingController(text: (original?.port ?? 10888).toString());
  late ShareKind kind = original == null ? ShareKind.off :
      original!.hotspot ? ShareKind.hotspot : ShareKind.lan;
  late bool hotspot = kind == ShareKind.hotspot;
  late LocalNetwork? network = original?.network;
  List<LocalNetwork> choices = [];
  String? notice;
  bool busy = false, loading = false;
  int revision = 0;
  Timer? bridgeWatch;
  bool polling = false;

  bool get active => widget.live && widget.link.sharing != null;
  bool get changed => widget.live &&
      (widget.link.phase != Phase.connected || widget.link.sharing != original);
  bool get selected => kind == (hotspot ? ShareKind.hotspot : ShareKind.lan);

  @override
  void initState() {
    super.initState();
    if (widget.live) widget.link.addListener(_liveChanged);
    if (!active) _watchNetwork();
  }

  void _liveChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (widget.live) widget.link.removeListener(_liveChanged);
    bridgeWatch?.cancel();
    port.dispose();
    super.dispose();
  }

  void _toggle() {
    setState(() {
      kind = selected ? ShareKind.off : hotspot ? ShareKind.hotspot : ShareKind.lan;
      network = null;
      choices = [];
      notice = null;
    });
    _watchNetwork();
  }

  void _watchNetwork() {
    bridgeWatch?.cancel();
    revision++;
    polling = loading = false;
    if (kind != ShareKind.off) _refresh();
    if (kind == ShareKind.hotspot) {
      bridgeWatch = Timer.periodic(const Duration(seconds: 3), (_) {
        if (mounted && !busy && !polling) _refresh(quiet: true);
      });
    }
  }

  Future<void> _refresh({bool quiet = false}) async {
    final id = ++revision;
    polling = true;
    if (!quiet) setState(() { loading = true; notice = null; });
    try {
      final all = await LocalNetwork.available();
      if (!mounted || id != revision) return;
      choices = all.where((n) => kind == ShareKind.lan || n.bridge).toList();
      network = choices.where((n) => n.address == network?.address &&
          n.index == network?.index && n.name == network?.name).firstOrNull;
      if (kind == ShareKind.hotspot && choices.length == 1) network = choices.single;
    } catch (_) {
      if (!mounted || id != revision) return;
      choices = [];
      network = null;
    } finally {
      if (mounted && id == revision) setState(() => polling = loading = false);
    }
  }

  Future<void> _save() async {
    if (busy) return;
    setState(() { busy = true; notice = null; });
    try {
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
      if (widget.live) {
        if (!await widget.link.liveShare(next)) {
          throw const FormatException('تغییر اشتراک انجام نشد. وضعیت اتصال و شبکه را بررسی کنید.');
        }
      } else {
        await widget.onSave(next);
      }
      if (mounted) Navigator.pop(context, true);
    } on FormatException catch (error) {
      notice = error.message.isEmpty ? 'اطلاعات اشتراک را بررسی کنید.' : error.message;
    } catch (_) {
      notice = _saveError;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _step(String number, String title, String text) => Row(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      CircleAvatar(radius: 10, backgroundColor: const Color(0xff1e3a8a),
        child: Text(number, style: const TextStyle(color: Colors.white, fontSize: 11))),
      const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        Text(text, style: TextStyle(color: settingsMuted(context), fontSize: 11.5)),
      ])),
    ]);

  Widget _panel(Widget child) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface,
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      borderRadius: BorderRadius.circular(15)),
    child: child);

  Widget _tabs() {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: 42, padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: colors.primary.withAlpha(19), borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        for (final (direct, label) in const [(false, 'اشتراک با پراکسی'), (true, 'اشتراک مستقیم')])
          Expanded(child: Material(
            borderRadius: BorderRadius.circular(9), color: direct == hotspot ? colors.surface : Colors.transparent,
            elevation: direct == hotspot ? 1 : 0,
            child: InkWell(key: ValueKey(direct ? 'share-hotspot' : 'share-lan'),
              borderRadius: BorderRadius.circular(9), onTap: () => setState(() { hotspot = direct; notice = null; }),
              child: Center(child: Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
                color: direct == hotspot ? colors.onSurface : settingsMuted(context))))))),
      ]));
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.live;
    final locked = changed || widget.link.shareBusy || (live && (hotspot || original?.hotspot == true));
    final otherSelected = !selected && kind != ShareKind.off;
    final canSave = !loading && !locked && !otherSelected && (!live || selected != active);
    return SettingsPage(
      title: 'اشتراک‌گذاری اتصال', subtitle: 'اتصال VPN را با دستگاه‌های دیگر به اشتراک بگذارید',
      notice: changed && !busy ? 'وضعیت اتصال تغییر کرد. صفحه را دوباره باز کنید.' : notice,
      onSave: canSave ? _save : null, busy: busy,
      saveLabel: live ? (active ? 'توقف اشتراک' : 'شروع اشتراک') : 'تأیید و ذخیره',
      child: ListView(padding: const EdgeInsets.fromLTRB(18, 14, 18, 14), children: [
        _tabs(),
        const SizedBox(height: 16),
        _panel(hotspot
          ? _step('۱', 'اتصال دستگاه‌های دیگر',
              'اشتراک اینترنت را در تنظیمات مک روشن کنید. پس از قطع اتصال ممکن است همچنان روشن بماند.')
          : Column(children: [
              _step('۱', 'فعال‌سازی اشتراک', 'اشتراک را فقط در شبکهٔ مورد اعتماد فعال کنید.'),
              const SizedBox(height: 12),
              Opacity(opacity: selected ? 1 : .45, child: _step('۲', 'تنظیم پراکسی روی دستگاه دوم',
                'پس از اتصال، کد را اسکن کنید یا اطلاعات پراکسی را وارد کنید.')),
            ])),
        const SizedBox(height: 12),
        _Option(key: const ValueKey('share-enable'), soft: true, height: 53,
          title: hotspot ? 'هات‌اسپات مستقیم' : 'اشتراک‌گذاری پراکسی',
          hint: live && selected == active ? (selected ? 'فعال' : 'غیرفعال')
              : selected ? (live ? 'آمادهٔ شروع' : 'برای اتصال بعدی') : active ? 'آمادهٔ توقف' : 'غیرفعال',
          value: selected, onTap: locked || otherSelected ? null : _toggle),
        const SizedBox(height: 14),
        if (active && !changed && original!.hotspot == hotspot)
          TextButton.icon(onPressed: () => showSharing(context, widget.link),
            icon: const Icon(Icons.info_outline), label: const Text('جزئیات اشتراک')),
        if (live && (hotspot || original?.hotspot == true))
          const Text('برای تغییر هات‌اسپات ابتدا اتصال را قطع کنید.')
        else if (otherSelected)
          const Text('ابتدا روش دیگر اشتراک‌گذاری را خاموش کنید.')
        else if (!selected && !active)
          Padding(padding: const EdgeInsets.only(top: 86),
            child: _panel(Text('برای مشاهدهٔ تنظیمات، اشتراک‌گذاری را فعال کنید.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: settingsMuted(context)))))
        else if (selected && !active) ...[
          if (hotspot) ...[
            if (widget.mode == Mode.proxy) const Text('با ذخیره، روش اتصال به وی‌پی‌ان سراسری تغییر می‌کند.'),
            const Text('شبکهٔ اشتراک به‌صورت خودکار شناسایی می‌شود. نشانی اینترنتی دستگاه دوم را بررسی کنید.'),
            TextButton.icon(icon: const Icon(Icons.open_in_new), label: const Text('تنظیمات اشتراک مک'),
              onPressed: () async {
                try {
                  if (await control.invokeMethod<bool>('sharingSettings') == true) return;
                } catch (_) {}
                if (mounted) setState(() => notice = 'در تنظیمات مک، بخش عمومی و سپس اشتراک‌گذاری را باز کنید.');
              }),
          ] else
            TextField(controller: port, textDirection: TextDirection.ltr, keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'درگاه')),
          Row(children: [
            const Expanded(child: Text('شبکهٔ اشتراک')),
            IconButton(onPressed: loading ? null : _refresh, icon: const Icon(Icons.refresh), tooltip: 'به‌روزرسانی شبکه‌ها'),
          ]),
          if (loading) const LinearProgressIndicator()
          else if (choices.isEmpty) Text(hotspot ? 'در انتظار شبکهٔ اشتراک اینترنت مک…' : 'شبکهٔ مناسب پیدا نشد.')
          else for (final n in choices)
            ListTile(contentPadding: EdgeInsets.zero,
              leading: Icon(network == n ? Icons.radio_button_checked : Icons.radio_button_unchecked),
              title: Text(n.address, textDirection: TextDirection.ltr), subtitle: Text(n.name, textDirection: TextDirection.ltr),
              onTap: () => setState(() => network = n)),
        ],
      ]),
    );
  }
}

// Credentials are rendered locally, once per open dialog. Drop the decoded
// image from Flutter's shared cache when the session or dialog ends.
class _ShareCode extends StatefulWidget {
  const _ShareCode(this.share);
  final Sharing share;
  @override
  State<_ShareCode> createState() => _ShareCodeState();
}

class _ShareCodeState extends State<_ShareCode> {
  Uint8List? bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final png = await control.invokeMethod<Uint8List>('qr', widget.share.qr);
      if (mounted && png != null && png.isNotEmpty) setState(() => bytes = png);
    } catch (_) {
      // The manual details remain available if Core Image is unavailable.
    }
  }

  @override
  void dispose() {
    final png = bytes;
    if (png != null) MemoryImage(png).evict();
    bytes = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => bytes == null ? const SizedBox.shrink() : Center(
    child: Container(padding: const EdgeInsets.all(18), color: Colors.white,
      child: Image.memory(bytes!, width: 176, height: 176,
        filterQuality: FilterQuality.none, isAntiAlias: false,
        semanticLabel: 'کد اتصال پروکسی', errorBuilder: (_, __, ___) => const SizedBox.shrink())));
}

Future<void> showSharing(BuildContext context, Connection link) async {
  final share = link.sharing;
  if (share == null || link.phase != Phase.connected) return;
  bool active() => link.sharing == share && link.phase == Phase.connected;
  await showDialog<void>(context: context, builder: (dialog) => Dialog(
    insetPadding: EdgeInsets.zero,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    child: SizedBox(width: 420, height: share.hotspot ? 320 : 640,
      child: AnimatedBuilder(animation: link, builder: (_, child) {
        final canStop = active() && !share.hotspot;
        Future<void> confirm() async {
          if (!canStop) {
            Navigator.pop(dialog);
            return;
          }
          final stopped = await link.liveShare(null);
          if (!dialog.mounted) return;
          if (stopped) {
            Navigator.pop(dialog);
          } else if (active()) {
            ScaffoldMessenger.of(dialog).showSnackBar(const SnackBar(content: Text('توقف اشتراک تأیید نشد.')));
          }
        }
        return SettingsPage(
          title: share.hotspot ? 'هات‌اسپات مک' : 'اشتراک با پراکسی',
          subtitle: 'اتصال دستگاه‌های دیگر', busy: link.shareBusy,
          saveLabel: canStop ? 'توقف اشتراک' : 'بستن', onSave: confirm,
          child: SingleChildScrollView(padding: const EdgeInsets.all(18), child: !active()
            ? const Text('اشتراک متوقف شد.')
            : share.hotspot
              ? Text(link.traffic.hotspotFlows == 0
                  ? 'هنوز ترافیکی از شبکهٔ اشتراک در اتصال امن دیده نشده است. نشانی اینترنتی دستگاه دوم را بررسی کنید.'
                  : 'تعداد ارتباط‌های مشاهده‌شده در اتصال امن  ' + faDigits(link.traffic.hotspotFlows) +
                      '\nمسیر و نشانی اینترنتی دستگاه دوم را هم بررسی کنید.')
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const Text('کد را اسکن کنید یا مشخصات را وارد کنید. رمز فقط برای همین اتصال معتبر است.',
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 10),
                  _ShareCode(share),
                  const SizedBox(height: 10),
                  for (final row in [('نشانی', share.network.address), ('درگاه', share.port.toString()),
                      ('نام کاربری', Sharing.user), ('رمز', share.password)]) ...[
                    Row(children: [
                      Text(row.$1, style: TextStyle(color: settingsMuted(dialog), fontSize: 12)),
                      const SizedBox(width: 12),
                      Expanded(child: SelectableText(row.$2, textDirection: TextDirection.ltr)),
                    ]),
                    const Divider(height: 14),
                  ],
                ])),
        );
      })),
  ));
}
