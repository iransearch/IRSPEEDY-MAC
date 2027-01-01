part of 'views.dart';

/// Only the signed-in dashboard may act on a widget request. Reuse its
/// account checks, consent dialogs, catalog and connection lifecycle.
class _FloatingHost {
  _FloatingHost(this.home);
  final _DashboardState home;
  static const _host = MethodChannel('com.irspeedy.client.mac/widgetHost');
  final rates = FloatingRates();
  Connection get link => home.link;
  bool open = false, _queued = false, _switching = false, _picker = false;
  int _epoch = 0, _list = 0;
  AccountSession? _account;
  bool? _residential;
  bool get _ready => open && home.mounted && !home.widget.busy && !home.widget.account.expired;
  bool get _canSwitch => !_switching && !home._loading && !link.shareBusy && link.sharing == null &&
      !link.zoneBusy && link.online && (link.phase == Phase.idle || link.phase == Phase.connected);

  Future<void> toggle() async {
    if (open) { dispose(); home._floatingChanged(); return; }
    if (!home.mounted || home._loading || home.widget.account.expired) return;
    final epoch = ++_epoch;
    open = true;
    _host.setMethodCallHandler(_request);
    link.addListener(schedule);
    link.catalog.addListener(schedule);
    appearance.addListener(schedule);
    Maintenance.updates.addListener(schedule);
    home._floatingChanged();
    try {
      if (await _host.invokeMethod<bool>('open', _snapshot()) == true) return;
    } catch (_) {}
    if (open && epoch == _epoch && home.mounted) {
      dispose();
      home._floatingChanged();
      ScaffoldMessenger.of(home.context).showSnackBar(const SnackBar(content: Text('ویجت باز نشد. دوباره تلاش کنید.')));
    }
  }

  void dispose() {
    if (!open) return;
    open = false;
    _epoch++;
    _picker = false;
    _switching = false;
    _account = null;
    rates.reset();
    link.removeListener(schedule);
    link.catalog.removeListener(schedule);
    appearance.removeListener(schedule);
    Maintenance.updates.removeListener(schedule);
    _host.setMethodCallHandler(null);
    unawaited(_host.invokeMethod<void>('close').catchError((_) {}));
  }

  void schedule() {
    if (!open || _queued) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (!open || !home.mounted) return;
      if (home.widget.busy || home.widget.account.expired) {
        dispose();
        home._floatingChanged();
        return;
      }
      unawaited(_host.invokeMethod<void>('update', _snapshot()).catchError((_) {}));
    });
  }

  Map<String, Object?> _snapshot() {
    if (!identical(_account, home.widget.account) || _residential != home._residential) {
      _account = home.widget.account;
      _residential = home._residential;
      _list++;
    }
    final choices = home._choices;
    final current = link.active ?? home._picked;
    final indices = {if (_picker) for (final (i, p) in choices.indexed) p: i};
    final index = choices.indexWhere((p) => p.id == home._selected);
    final automatic = !home._residential && index == -1;
    final proxy = !link.preferences.requiresTunnel && link.sharing?.hotspot != true;
    return {
      ...floatingMetrics(link, rates), 'theme': appearance.value.name,
      'mode': (link.phase == Phase.idle ? home._mode : link.mode).name,
      'smart': automatic, 'proxy': proxy, 'version': _list, 'selected': index,
      'change': _canSwitch, 'online': link.online,
      'power': !_switching && !home._loading && link.phase != Phase.stopping &&
          (link.phase != Phase.idle || (link.online && choices.isNotEmpty &&
          (!home._residential || (current != null && !current.quotaExhausted &&
              link.catalog.latency(current) != null)))),
      // In an automatic pool individual flows can use different countries.
      if (current != null && !automatic) 'current': floatingRow(current, link.catalog, index),
      if (_picker) 'rows': [
        if (!home._residential) {'index': -1, 'title': 'انتخاب هوشمند', 'code': '', 'enabled': true},
        for (final p in link.catalog.ordered(choices)) floatingRow(p, link.catalog, indices[p]!),
      ],
    };
  }

  Future<dynamic> _request(MethodCall call) async {
    if (!_ready) return false;
    if (call.method == 'picker') {
      _picker = call.arguments == true;
      schedule();
      return true;
    }
    if (call.method == 'dismiss') {
      dispose();
      home._floatingChanged();
      return true;
    }
    if (home._loading || _switching || ModalRoute.of(home.context)?.isCurrent != true) return false;
    if (call.method == 'power') {
      // Do not turn a delayed cancel click into a fresh connection.
      if (call.arguments != link.phase.name || link.phase == Phase.stopping) return false;
      if (link.phase != Phase.idle) {
        await link.stop();
        return true;
      }
      if (!link.online || (home._residential && home._picked == null)) return false;
      unawaited(_connect(_epoch));
      return true;
    }
    if (!_canSwitch) return false;
    var selected = home._selected;
    var mode = home._mode;
    if (call.method == 'mode') {
      if (call.arguments == 'proxy') {
        if (link.preferences.requiresTunnel) return false;
        mode = Mode.proxy;
      } else if (call.arguments == 'tunnel') {
        mode = Mode.tunnel;
      } else { return false; }
    } else if (call.method == 'select' && call.arguments is Map) {
      final data = call.arguments as Map;
      final index = data['index'];
      final choices = home._choices;
      if (!_picker || data['version'] != _list || !identical(_account, home.widget.account) ||
          _residential != home._residential || index is! int || index < -1 || index >= choices.length) return false;
      final pool = index < 0 ? null : choices[index];
      if (pool?.quotaExhausted == true ||
          (home._residential && (pool == null || link.catalog.latency(pool) == null))) return false;
      selected = pool?.id;
    } else { return false; }
    if (selected == home._selected && mode == home._mode) return true;
    final epoch = _epoch;
    final account = home.widget.account;
    final family = home._residential;
    final reconnect = link.phase == Phase.connected;
    if (reconnect) {
      _switching = true;
      try { await link.stop(); }
      finally { if (epoch == _epoch) { _switching = false; schedule(); } }
      if (!_ready || _epoch != epoch || link.phase != Phase.idle || !_canSwitch ||
          link.message != null || !identical(home.widget.account, account) ||
          family != home._residential || ModalRoute.of(home.context)?.isCurrent != true) return false;
    }
    home._applySelection(selected, mode);
    schedule();
    if (reconnect) unawaited(_connect(epoch));
    return true;
  }

  Future<void> _connect(int epoch) async {
    if (link.needsInstallation && home._mode != Mode.proxy) {
      await _host.invokeMethod<void>('reveal');
    }
    if (!_ready || epoch != _epoch) return;
    await home._connect();
    if (_ready && epoch == _epoch && link.phase == Phase.idle && link.message != null) {
      await _host.invokeMethod<void>('reveal');
    }
  }
}
