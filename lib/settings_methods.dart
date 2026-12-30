part of 'settings.dart';

class _Methods extends StatefulWidget {
  const _Methods({required this.initial, required this.mode, required this.onSave,
    required this.hotspot, required this.pickOnOpen});
  final RoutePreferences initial;
  final Mode mode;
  final bool hotspot, pickOnOpen;
  final Future<void> Function(RoutePreferences, Mode) onSave;

  @override
  State<_Methods> createState() => _MethodsState();
}

class _MethodsState extends State<_Methods> {
  late Mode mode = widget.mode;
  late Set<String> apps = widget.initial.apps.toSet();
  late bool split = widget.initial.split;
  late bool gaming = widget.initial.gaming;
  late bool reconnect = widget.initial.reconnect;
  late List<String> vpn = widget.initial.vpn, direct = widget.initial.direct;
  bool busy = false;
  String? notice;

  @override
  void initState() {
    super.initState();
    if (widget.pickOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pickApps(perApp: true);
      });
    }
  }

  Future<void> _pickApps({bool perApp = false}) async {
    final picked = await Navigator.push<_AppSelection>(context, MaterialPageRoute(
      builder: (_) => _AppPicker(apps, enabled: split || perApp, perApp: perApp)));
    if (picked == null || !mounted) return;
    setState(() {
      apps = picked.apps;
      split = !perApp && picked.enabled;
      if (picked.enabled) {
        gaming = false;
        mode = perApp ? Mode.perApp : Mode.tunnel;
      } else if (mode == Mode.perApp && apps.isEmpty) {
        mode = Mode.tunnel;
      }
      notice = null;
    });
  }

  void _choose(Mode value) {
    if (value == Mode.perApp) {
      _pickApps(perApp: true);
      return;
    }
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
      builder: (_) => _RouteEditor(vpn: vpn, direct: direct, split: split || mode == Mode.perApp)));
    if (updated != null && mounted) {
      setState(() { vpn = updated.vpn; direct = updated.direct; notice = null; });
    }
  }

  Future<void> _save() async {
    if (busy) return;
    if ((split || mode == Mode.perApp) && apps.isEmpty) {
      setState(() => notice = 'حداقل یک برنامه را انتخاب کنید.');
      return;
    }
    setState(() { busy = true; notice = null; });
    try {
      await widget.onSave(RoutePreferences(apps: apps.toList(), split: split, gaming: gaming,
          direct: direct, vpn: vpn, reconnect: reconnect, shield: widget.initial.shield), mode);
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
    child: _CardList(children: [
      _Option(key: const ValueKey('mode-tunnel'), icon: Icons.language,
        title: 'وی‌پی‌ان سراسری', hint: split ? 'تقسیم تونل روشن است' : gaming ? 'DNS هوشمند روشن است' : 'اتصال کل ترافیک مک به VPN',
        value: mode == Mode.tunnel, onTap: () => _choose(Mode.tunnel)),
      _Option(key: const ValueKey('mode-proxy'), icon: Icons.dns_outlined, accent: const Color(0xff7c3aed),
        title: 'پروکسی سیستمی', hint: 'اعمال روی تنظیمات شبکه مک',
        value: mode == Mode.proxy, onTap: () => _choose(Mode.proxy)),
      _Option(key: const ValueKey('mode-apps'), icon: Icons.shuffle, accent: const Color(0xfff59e0b),
        title: 'پروکسی‌فایر', hint: mode == Mode.perApp
            ? 'انتخاب برنامه‌ها  ·  ${faDigits(apps.length)}' : 'اتصال برنامه‌های خاص در مک',
        value: mode == Mode.perApp, onTap: () => _choose(Mode.perApp)),
      _Option(key: const ValueKey('settings-dns'), icon: Icons.language, accent: const Color(0xff2563eb),
        title: 'DNS هوشمند', hint: 'حالت بازی با اینترنت مستقیم و DNS امن',
        value: gaming, onTap: () => setState(() {
          gaming = !gaming;
          if (gaming) { mode = Mode.tunnel; split = false; }
          notice = null;
        })),
      _Option(key: const ValueKey('settings-split'), icon: Icons.call_split, accent: const Color(0xff0d9488),
        title: 'تقسیم تونل', hint: 'انتخاب برنامه‌هایی که از تونل امن عبور کنند',
        status: split ? 'فعال' : 'غیرفعال', onTap: () => _pickApps()),
      _Option(key: const ValueKey('settings-routes'), icon: Icons.route_outlined, accent: const Color(0xff64748b),
        title: 'مسیر سایت‌ها و نشانی‌ها', hint: 'انتخاب مقصدهای امن یا مستقیم', onTap: _routes),
      _Option(key: const ValueKey('settings-reconnect'), icon: Icons.sync, accent: const Color(0xff0891b2),
        title: 'اتصال مجدد خودکار', hint: 'هنگام اشتراک‌گذاری غیرفعال است',
        value: reconnect, onTap: () => setState(() => reconnect = !reconnect)),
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
      controller: field, enabled: enabled, minLines: 5, maxLines: 7, maxLength: 65536,
      textDirection: TextDirection.ltr, autocorrect: false, enableSuggestions: false,
      decoration: InputDecoration(labelText: label, counterText: '', hintText: 'example.com\n192.0.2.0/24'));

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: 'مسیر سایت‌ها و نشانی‌ها', subtitle: 'تنظیم مسیر هر مقصد',
    onSave: _save, notice: notice,
    child: ListView(padding: const EdgeInsets.all(18), children: [
      const Text('در هر سطر یک دامنه یا نشانی وارد کنید. دامنه شامل زیردامنه‌ها نیز می‌شود.'),
      const SizedBox(height: 20),
      _destinations(vpn, 'همیشه در اتصال امن'),
      const SizedBox(height: 20),
      _destinations(direct, 'اتصال مستقیم', enabled: !widget.split),
      if (widget.split) const Text('با انتخاب برنامه‌ها، فهرست مستقیم اعمال نمی‌شود.'),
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
      child: _CardList(children: [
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
  const _AppPicker(this.selected, {required this.enabled, required this.perApp});
  final Set<String> selected;
  final bool enabled, perApp;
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
    return SettingsPage(
      title: widget.perApp ? 'انتخاب برنامه‌ها' : 'تقسیم تونل',
      subtitle: 'انتخاب برنامه‌هایی که از تونل امن عبور کنند',
      notice: error,
      onSave: loading ? null : () {
        if (enabled && selected.isEmpty) {
          setState(() => error = 'حداقل یک برنامه را انتخاب کنید.');
          return;
        }
        Navigator.pop<_AppSelection>(context, (apps: selected, enabled: enabled));
      },
      child: Padding(padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (!widget.perApp) ...[
            _Option(key: const ValueKey('split-enable'), soft: true, height: 53,
              title: 'فعال‌سازی تقسیم تونل',
              hint: enabled ? 'برنامه‌های انتخابی و ناشناس از تونل عبور می‌کنند' : 'غیرفعال',
              hintColor: enabled ? const Color(0xff17a366) : null,
              value: enabled, onTap: () => setState(() { enabled = !enabled; error = null; })),
            const SizedBox(height: 10),
          ],
          Expanded(child: ExcludeFocus(excluding: !enabled, child:
            IgnorePointer(ignoring: !enabled, child:
              AnimatedOpacity(opacity: enabled ? 1 : .4, duration: const Duration(milliseconds: 160),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  TextField(onChanged: (text) => setState(() => search = text.trim().toLowerCase()),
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
                        onPressed: loading ? null : () => _load('pickApps'))),
                      PopupMenuButton<String>(enabled: !loading, tooltip: 'گزینه‌های بیشتر',
                        onSelected: _load, itemBuilder: (_) => [
                          for (final (method, label) in const [
                            ('pickFiles', 'افزودن فایل اجرایی'), ('pickFolder', 'افزودن پوشه'),
                            ('applications', 'تازه‌سازی فهرست'),
                          ]) PopupMenuItem(value: method, child: Text(label)),
                        ]),
                    ]),
                  )),
                  Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text('${faDigits(selected.length)} از ۱۲۸ انتخاب شده', style: TextStyle(color: settingsMuted(context), fontSize: 11.5)),
                    for (final (select, text) in const [(true, 'انتخاب همه'), (false, 'لغو انتخاب همه')])
                      TextButton(
                        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6),
                          textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                        onPressed: loading || (select ? checked == visible.length : checked == 0)
                          ? null : () => setState(() => _select(visible, select)),
                        child: Text(text)),
                    Text('${faDigits(visible.length)} مورد', style: TextStyle(fontSize: 11.5, color: settingsMuted(context))),
                  ]),
                  if (loading) const LinearProgressIndicator(),
                  Expanded(child: visible.isEmpty && !loading ? const Center(child: Text('برنامه‌ای پیدا نشد.')) :
                    ListView.separated(itemCount: visible.length, separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final path = visible[i];
                        return _Option(height: 54, icon: path.endsWith('.app') ? Icons.apps : Icons.insert_drive_file_outlined,
                          ltr: true, title: _name(path), hint: path, value: selected.contains(path),
                          onTap: () => setState(() => _select([path], !selected.contains(path))));
                      })),
                ]))))),
        ]),
      ),
    );
  }
}
