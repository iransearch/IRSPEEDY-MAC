import 'dart:convert';
import 'dart:io';
import 'dart:math';

const serviceLabels = {
  'google': 'Google', 'youtube': 'YouTube',
  'instagram': 'Instagram', 'telegram': 'Telegram',
};

typedef Bytes = ({int up, int down});

class AppUsage {
  final totals = <String, Bytes>{};
  final _previous = <String, Bytes>{};
  bool dirty = false;

  void begin() => _previous.clear();
  void reset() {
    // Keep the session baseline. A reset must not replay old counters.
    totals.clear();
    dirty = true;
  }

  void addBack(String saved) {
    final old = AppUsage()..read(saved, restoring: true);
    for (final item in old.totals.entries) {
      final current = totals[item.key] ?? (up: 0, down: 0);
      totals[item.key] = (up: current.up + item.value.up, down: current.down + item.value.down);
    }
    dirty = true;
  }

  String save() => jsonEncode({
    for (final item in totals.entries) item.key: [item.value.up, item.value.down]
  });

  bool read(String data, {bool restoring = false}) {
    if (data.length > 262144) return false;
    final obj = jsonDecode(data);
    if (obj is! Map || obj.length > 512) return false;
    var complete = true;
    for (final item in obj.entries) {
      final name = item.key, pair = item.value;
      if (name is! String || name.isEmpty || utf8.encode(name).length > 256 ||
          RegExp(r'[/\\\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(name) ||
          pair is! List || pair.length != 2 || !pair.every((n) => n is int && n >= 0)) {
        complete = false;
        continue;
      }
      final Bytes value = (up: pair[0] as int, down: pair[1] as int);
      if (restoring) {
        totals[name] = value;
        continue;
      }
      final before = _previous[name] ?? (up: 0, down: 0);
      _previous[name] = value;
      final up = max(0, value.up - before.up), down = max(0, value.down - before.down);
      if (up == 0 && down == 0) continue;
      final key = totals.length >= 511 && !totals.containsKey(name) ? '__other__' : name;
      final old = totals[key] ?? (up: 0, down: 0);
      totals[key] = (up: old.up + up, down: old.down + down);
      dirty = true;
    }
    return complete;
  }
}

class ExitInfo {
  String? ip, zone;
  Map<String, bool>? checks;
  bool locating = false, testing = false, requested = false;
  void clear() {
    ip = zone = null;
    checks = null;
    locating = testing = requested = false;
  }

  void read(String line) {
    if (line.length > 1024) return;
    if (line.startsWith('LOCATION ')) {
      final data = jsonDecode(line.substring(9)) as Map;
      final address = InternetAddress.tryParse(data['ip'] as String);
      ip = address != null && !address.isLoopback && !address.isLinkLocal &&
          !address.isMulticast && !address.address.contains('%') ? address.address : null;
      final value = data['zone'];
      zone = ip != null && value is String && value.length < 81 &&
          RegExp(r'^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$').hasMatch(value) ? value : null;
      locating = false;
    } else if (line.startsWith('CHECK ')) {
      final data = jsonDecode(line.substring(6)) as Map;
      if (!serviceLabels.keys.every((key) => data[key] is bool)) return;
      checks = {for (final key in serviceLabels.keys) key: data[key] as bool};
      testing = false;
    }
  }
}
