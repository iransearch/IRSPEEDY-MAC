import 'account.dart';
import 'catalog.dart';
import 'connection.dart';
import 'policy.dart';

/// STATS is cumulative for both the service and the local proxy. Never use
/// app history, a UI timer, or the age of an already running session as a rate.
class FloatingRates {
  Traffic? _last;
  Duration _at = Duration.zero;
  final _up = <double>[], _down = <double>[];

  void reset() {
    _last = null;
    _up.clear();
    _down.clear();
  }

  void sample(Traffic bytes, Duration at) {
    final old = _last;
    final us = (at - _at).inMicroseconds;
    if (old != null && us == 0) return;
    if (old == null || us < 0 || us > 5000000 || bytes.up < old.up || bytes.down < old.down) {
      reset();
    } else {
      // Bytes / microsecond is decimal MB/s.
      _up.add((bytes.up - old.up) / us);
      _down.add((bytes.down - old.down) / us);
      if (_up.length > 25) {
        _up.removeAt(0);
        _down.removeAt(0);
      }
    }
    _at = at;
    _last = bytes;
  }

  Map<String, Object> values() => {
    'up': List<double>.of(_up), 'down': List<double>.of(_down),
  };
}

/// Send only a display label, ISO code, measured latency and an ephemeral
/// index. Pool IDs, subscription links and credentials stay in the dashboard.
Map<String, Object?> floatingRow(ServerPool pool, ServerCatalog catalog, int index) {
  final latency = catalog.latency(pool);
  return {
    'index': index, 'title': poolLabel(pool), 'code': poolCode(pool),
    'ms': latency, 'enabled': !pool.quotaExhausted && (!pool.residential || latency != null),
  };
}

Map<String, Object?> floatingMetrics(Connection link, FloatingRates rates) {
  final connected = link.phase == Phase.connected;
  if (connected) {
    rates.sample(link.traffic, link.trafficAt);
  } else {
    rates.reset();
  }
  return {
    'phase': link.phase.name, 'seconds': connected ? link.uptime.elapsed.inSeconds : 0,
    ...rates.values(),
  };
}
