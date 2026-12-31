part of 'settings.dart';

class _Methods extends StatefulWidget {
  const _Methods({required this.initial, required this.mode, required this.onSave,
    required this.hotspot});
  final RoutePreferences initial;
  final Mode mode;
  final bool hotspot;
  final Future<void> Function(RoutePreferences, Mode) onSave;

  @override
  State<_Methods> createState() => _MethodsState();
}

class _MethodsState extends State<_Methods> {
  late Mode mode = widget.mode;
  late Set<String> apps = widget.initial.apps.toSet();
  late bool split = widget.initial.split;
  late bool gaming = widget.initial.gaming;
  late List<String> vpn = widget.initial.vpn, direct = widget.initial.direct;
  bool busy = false;
  String? notice;

  Future<void> _pickApps() async {
    final picked = await Navigator.push<_AppSelection>(context, MaterialPageRoute(
      builder: (_) => _AppPicker(apps, enabled: split)));
    if (picked == null || !mounted) return;
    setState(() {
      apps = picked.apps;
      split = picked.enabled;
      if (picked.enabled) {
        gaming = false;
        mode = Mode.tunnel;
      }
      notice = null;
    });
  }

  void _choose(Mode value) {
    setState(() {
      if (value == Mode.proxy && (widget.hotspot || split || gaming)) {
        notice = widget.hotspot ? 'ابتدا اشتراک مستقیم را خاموش کنید.'
            : split ? 'ابتدا تقسیم تونل را خاموش کنید.' : 'ابتدا DNS هوشمند را خاموش کنید.';
        return;
      }
      mode = value;
      notice = null;
    });
  }

  Future<void> _routes() async {
    final updated = await Navigator.push<_Destinations>(context, MaterialPageRoute(
      builder: (_) => _RouteEditor(vpn: vpn, direct: direct, split: split)));
    if (updated != null && mounted) {
      setState(() { vpn = updated.vpn; direct = updated.direct; notice = null; });
    }
  }

  Future<void> _save() async {
    if (busy) return;
    if (split && apps.isEmpty) {
      setState(() => notice = 'حداقل یک برنامه را انتخاب کنید.');
      return;
    }
    setState(() { busy = true; notice = null; });
    try {
      await widget.onSave(RoutePreferences(apps: apps.toList(), split: split, gaming: gaming,
          direct: direct, vpn: vpn, shield: widget.initial.shield), mode);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() => notice = _saveError);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'روش‌های اتصال', subtitle: 'فعال‌سازی و غیرفعال‌سازی روش‌های اتصال',
    onSave: _save, busy: busy, notice: notice,
    child: SettingsGroup(children: [
      _Option(large: true, key: const ValueKey('mode-tunnel'), icon: Icons.language,
        title: 'وی‌پی‌ان سراسری', hint: split ? 'تقسیم تونل روشن است' : gaming ? 'DNS هوشمند روشن است' : 'اتصال کل ترافیک مک به VPN',
        value: mode == Mode.tunnel, onTap: () => _choose(Mode.tunnel)),
      _Option(large: true, key: const ValueKey('mode-proxy'), icon: Icons.dns_outlined, accent: const Color(0xff7c3aed),
        title: 'پروکسی سیستمی', hint: 'اعمال روی تنظیمات شبکه مک',
        value: mode == Mode.proxy, onTap: () => _choose(Mode.proxy)),
      _Option(large: true, key: const ValueKey('settings-dns'), icon: Icons.language, accent: const Color(0xff2563eb),
        title: 'DNS هوشمند', hint: 'حالت بازی با اینترنت مستقیم و DNS امن',
        value: gaming, onTap: () => setState(() {
          gaming = !gaming;
          if (gaming) { mode = Mode.tunnel; split = false; }
          notice = null;
        })),
      _Option(large: true, key: const ValueKey('settings-split'), icon: Icons.call_split, accent: const Color(0xff0d9488),
        title: 'تقسیم تونل', hint: 'انتخاب برنامه‌هایی که از تونل امن عبور کنند',
        onTap: () => _pickApps()),
      _Option(large: true, key: const ValueKey('settings-routes'), icon: Icons.route_outlined, accent: const Color(0xff64748b),
        title: 'مسیر سایت‌ها و نشانی‌ها', hint: 'انتخاب مقصدهای امن یا مستقیم', onTap: _routes),
    ]),
  );
}

typedef _Destinations = ({List<String> vpn, List<String> direct});

class _RouteEditor extends StatefulWidget {
  const _RouteEditor({required this.vpn, required this.direct, required this.split});
  final List<String> vpn, direct;
  final bool split;
  @override
  State<_RouteEditor> createState() => _RouteEditorState();
}

class _RouteEditorState extends State<_RouteEditor> {
  late final vpn = TextEditingController(text: widget.vpn.join('\n'));
  late final direct = TextEditingController(text: widget.direct.join('\n'));
  String? notice;

  @override
  void dispose() {
    vpn.dispose();
    direct.dispose();
    super.dispose();
  }

  void _save() {
    try {
      final bypass = parseDestinations(direct.text), protected = parseDestinations(vpn.text);
      if (bypass.any(protected.contains)) {
        setState(() => notice = 'یک مقصد در هر دو فهرست ثبت شده است.');
        return;
      }
      Navigator.pop<_Destinations>(context, (vpn: protected, direct: bypass));
    } on FormatException {
      setState(() => notice = 'نام دامنه یا نشانی شبکه را بررسی کنید.');
    }
  }

  Widget _destinations(TextEditingController field, String label, {bool enabled = true}) => TextField(
      controller: field, enabled: enabled, minLines: 2, maxLines: 6, maxLength: 65536,
      textDirection: TextDirection.ltr, autocorrect: false, enableSuggestions: false,
      decoration: InputDecoration(labelText: label, alignLabelWithHint: true, counterText: '', hintText: 'example.com\n192.0.2.0/24'));

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'مسیر سایت‌ها و نشانی‌ها', subtitle: 'تنظیم مسیر هر مقصد',
    onSave: _save, notice: notice,
    child: SettingsGroup(children: [
      const SettingsInset(Text('در هر سطر یک دامنه یا نشانی وارد کنید. دامنه شامل زیردامنه‌ها نیز می‌شود.',
        style: TextStyle(fontSize: 12))),
      SettingsInset(_destinations(vpn, 'همیشه در اتصال امن')),
      SettingsInset(_destinations(direct, 'اتصال مستقیم', enabled: !widget.split)),
      if (widget.split) const SettingsInset(Text('با انتخاب برنامه‌ها، فهرست مستقیم اعمال نمی‌شود.')),
    ]),
  );
}

class _Shield extends StatefulWidget {
  const _Shield({required this.initial, required this.onSave});
  final List<String> initial;
  final Future<void> Function(List<String>) onSave;
  @override
  State<_Shield> createState() => _ShieldState();
}

class _ShieldState extends State<_Shield> {
  late final filters = widget.initial.toSet();
  bool busy = false;
  String? notice;

  static const icons = {
    'google-ads': (Icons.campaign_outlined, Color(0xfff97316)),
    'category-ads-all': (Icons.visibility_outlined, Color(0xff0ea5e9)),
    'category-porn': (Icons.warning_amber_rounded, Color(0xffef4444)),
    'social': (Icons.hub_outlined, Color(0xff8b5cf6)),
    'category-cryptocurrency': (Icons.currency_bitcoin, Color(0xffd97706)),
    'category-gambling': (Icons.casino_outlined, Color(0xffec4899)),
    'phishing': (Icons.phishing, Color(0xff0d9488)),
    'malware': (Icons.bug_report_outlined, Color(0xff64748b)),
  };

  Future<void> _save() async {
    if (busy) return;
    setState(() { busy = true; notice = null; });
    try {
      await widget.onSave(filters.toList());
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) setState(() => notice = _saveError);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SettingsPage(
      title: 'تنظیمات شیلد', subtitle: 'محافظت هوشمند در برابر تهدیدهای آنلاین',
      onSave: _save, busy: busy, notice: notice,
      child: SettingsGroup(children: [
        for (final entry in shieldOptions.entries)
          _Option(key: ValueKey('shield-${entry.key}'),
            icon: icons[entry.key]?.$1 ?? Icons.shield_outlined, accent: icons[entry.key]?.$2,
            title: entry.value, value: filters.contains(entry.key),
            hint: filters.contains(entry.key) ? 'این محتوا مسدود می‌شود' : 'این محتوا آزاد است',
            hintColor: filters.contains(entry.key)
                ? (dark ? const Color(0xff49d899) : const Color(0xff159a63))
                : (dark ? const Color(0xffff818a) : const Color(0xffdc2626)),
            onTap: () => setState(() {
              if (!filters.remove(entry.key)) filters.add(entry.key);
            })),
      ]),
    );
  }
}

typedef _AppSelection = ({Set<String> apps, bool enabled});

class _AppPicker extends StatefulWidget {
  const _AppPicker(this.selected, {required this.enabled});
  final Set<String> selected;
  final bool enabled;
  @override
  State<_AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<_AppPicker> {
  late final selected = {...widget.selected};
  late final paths = {...widget.selected};
  late bool enabled = widget.enabled;
  String search = '';
  String? error;
  bool loading = false;

  @override
  void initState() {
    super.initState();
    _load('applications');
  }

  void _select(Iterable<String> values, bool add) {
    if (!enabled) return;
    error = null;
    if (!add) {
      selected.removeAll(values);
      return;
    }
    final next = selected.union(values.toSet());
    if (next.length > 128) {
      error = 'انتخاب به ' + faDigits(next.length) + ' مورد می‌رسد. حداکثر ۱۲۸ مورد مجاز است. فهرست را محدود کنید.';
      return;
    }
    selected.addAll(next);
  }

  Future<void> _load(String method) async {
    setState(() { loading = true; error = null; });
    try {
      final results = await control.invokeListMethod<String>(method);
      if (!mounted || results == null) return;
      final valid = results.where(validBundle).toList();
      paths.addAll(valid);
      if (valid.length != results.length) {
        error = 'بعضی مسیرها معتبر نیستند. انتخاب‌های قبلی تغییری نکرد.';
      } else if (method != 'applications' && valid.isNotEmpty) {
        _select(valid, true);
      }
    } on PlatformException catch (failure) {
      error = failure.code == 'selection'
          ? 'فایل اجرایی یا پوشه‌ای با حداکثر ۱۲۸ برنامه و فایل اجرایی انتخاب کنید.'
          : 'خواندن فهرست برنامه‌ها انجام نشد.';
    } catch (_) {
      error = 'خواندن فهرست برنامه‌ها انجام نشد.';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  String _name(String path) => path.split('/').last.replaceFirst(RegExp(r'\.app$'), '');

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final visible = paths.where((p) => p.toLowerCase().contains(search)).toList()
      ..sort((a, b) => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()));
    final checked = visible.where(selected.contains).length;
    final canPick = enabled && !loading;
    return SettingsPage(
      title: 'تقسیم تونل',
      subtitle: 'انتخاب برنامه‌هایی که از تونل امن عبور کنند',
      notice: error,
      onSave: loading ? null : () {
        if (enabled && selected.isEmpty) {
          setState(() => error = 'حداقل یک برنامه را انتخاب کنید.');
          return;
        }
        Navigator.pop<_AppSelection>(context, (apps: selected, enabled: enabled));
      },
      child: SettingsGroup(children: [
        _Option(key: const ValueKey('split-enable'), large: true, height: 64,
          icon: Icons.call_split, accent: const Color(0xff0d9488),
          title: 'فعال‌سازی تقسیم تونل',
          hint: 'برنامه‌های انتخابی و ناشناس از تونل عبور می‌کنند',
          value: enabled, onTap: () => setState(() { enabled = !enabled; search = ''; error = null; })),
        SettingsInset(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(key: ValueKey(enabled), enabled: enabled,
            onChanged: (text) => setState(() => search = text.trim().toLowerCase()),
            decoration: const InputDecoration(hintText: 'جستجوی برنامه',
              prefixIcon: Icon(Icons.search, size: 19), isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: 12, horizontal: 14))),
          const SizedBox(height: 10),
          SizedBox(height: 44, child: DecoratedBox(
            decoration: BoxDecoration(border: Border.all(color: colors.primary.withAlpha(65)),
              color: colors.primary.withAlpha(7), borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              Expanded(child: TextButton.icon(
                style: TextButton.styleFrom(alignment: Alignment.centerRight),
                icon: const Icon(Icons.add_circle, size: 22), label: const Text('افزودن برنامه'),
                onPressed: canPick ? () => _load('pickApps') : null)),
              PopupMenuButton<String>(key: const ValueKey('split-more'), enabled: canPick, tooltip: 'گزینه‌های بیشتر',
                color: colors.surface, elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: colors.outlineVariant)),
                onSelected: _load, itemBuilder: (_) => [
                  for (final (method, label) in const [
                    ('pickFiles', 'افزودن فایل اجرایی'), ('pickFolder', 'افزودن پوشه'),
                  ]) PopupMenuItem(value: method, child: Text(label)),
                ]),
            ]),
          )),
        ])),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child:
          Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('${faDigits(selected.length)} از ۱۲۸ انتخاب شده', style: TextStyle(color: settingsMuted(context), fontSize: 11.5)),
            for (final (select, text) in const [(true, 'انتخاب همه'), (false, 'لغو انتخاب همه')])
              TextButton(
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6),
                  textStyle: const TextStyle(fontFamily: 'Vazirmatn', fontSize: 11.5, fontWeight: FontWeight.bold)),
                onPressed: !canPick || (select ? checked == visible.length : checked == 0)
                  ? null : () => setState(() => _select(visible, select)),
                child: Text(text)),
            Text('${faDigits(visible.length)} مورد', style: TextStyle(fontSize: 11.5, color: settingsMuted(context))),
          ])),
        if (loading) const LinearProgressIndicator(),
        if (visible.isEmpty && !loading)
          const SettingsInset(Center(child: Text('برنامه‌ای پیدا نشد.')))
        else if (visible.isNotEmpty)
          ConstrainedBox(constraints: const BoxConstraints(maxHeight: 274),
            child: ListView.separated(
              primary: false, shrinkWrap: true, padding: EdgeInsets.zero,
              itemCount: visible.length,
              separatorBuilder: (_, __) => const Divider(height: 1, indent: 14, endIndent: 14),
              itemBuilder: (_, i) {
                final path = visible[i];
                return _Option(height: 54, appPath: path,
                  icon: path.endsWith('.app') ? Icons.apps : Icons.insert_drive_file_outlined,
                  ltr: true, title: _name(path), hint: path, value: selected.contains(path),
                  onTap: enabled ? () => setState(() => _select([path], !selected.contains(path))) : null);
              })),
      ]),
    );
  }
}

class _ApplicationIcon extends StatelessWidget {
  const _ApplicationIcon({required this.path, required this.fallback});

  final String path;
  final Widget fallback;
  static const _size = 36.0;

  // Share in-flight requests and PNG bytes across scrolling, searches and
  // reopening the picker. Never persist local paths or icons to disk.
  static final _cache = <(String, int), ({DateTime until, Future<Uint8List?> data})>{};

  Future<Uint8List?> _load((String, int) key) {
    final now = DateTime.now();
    final hit = _cache.remove(key);
    if (hit != null && hit.until.isAfter(now)) {
      _cache[key] = hit;
      return hit.data;
    }
    if (_cache.length >= 96) _cache.remove(_cache.keys.first);
    final data = control.invokeMethod<Uint8List>('applicationIcon', {
      'path': key.$1, 'pixels': key.$2,
    });
    _cache[key] = (until: now.add(const Duration(minutes: 5)), data: data);
    return data;
  }

  @override
  Widget build(BuildContext context) {
    final pixels = (_size * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(36, 144).toInt();
    final key = (path, pixels);
    // A row can be reused for a different app or moved to another display.
    // Key the future by both inputs so it cannot show a previous app's image.
    return FutureBuilder<Uint8List?>(
      key: ValueKey(key), future: _load(key),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) return fallback;
        return Image.memory(bytes, width: _size, height: _size, scale: pixels / _size,
          filterQuality: FilterQuality.high, excludeFromSemantics: true,
          frameBuilder: (_, child, frame, __) => frame == null ? fallback : child,
          errorBuilder: (_, __, ___) => fallback);
      },
    );
  }
}
