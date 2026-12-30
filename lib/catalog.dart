import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'account.dart';

String faDigits(Object value) => value.toString().replaceAllMapped(
    RegExp(r'[0-9٠-٩]'), (match) => '۰۱۲۳۴۵۶۷۸۹'[match[0]!.codeUnitAt(0) & 15]);

// Preserve operator labels and numbers. Only translate known country prefixes.
const _aliases = {
  'uk': 'GB', 'england': 'GB', 'great britain': 'GB',
  'united states of america': 'US', 'america': 'US',
  'uae': 'AE', 'emirates': 'AE', 'turkey': 'TR', 'türkiye': 'TR',
  'russia': 'RU', 'iran': 'IR', 'south korea': 'KR', 'taiwan': 'TW',
  'czech republic': 'CZ', 'vietnam': 'VN', 'moldova': 'MD',
  'new york': 'US', 'chicago': 'US',
};

final Map<String, String> _isoByName = {
  for (final item in _countries.entries) item.key.toLowerCase(): item.key,
  for (final item in _countries.entries) item.value.$1: item.key,
  for (final item in _countries.entries) item.value.$2: item.key,
  for (final item in _countries.entries) item.value.$3: item.key,
  ..._aliases,
};

(String, String) _prefix(String label) {
  final normalized = label.toLowerCase();
  // Try the longest recognized prefix at a letter boundary. Match DE01 but
  // never infer Germany from a name such as Denver.
  for (var n = min(normalized.length, 64); n >= 2; n--) {
    final code = _isoByName[normalized.substring(0, n)];
    if (code == null) continue;
    if (n < normalized.length &&
        RegExp(r'\p{L}', unicode: true).hasMatch(normalized[n])) continue;
    return (code, label.substring(n));
  }
  return ('', label);
}

String _country(ServerPool pool) {
  final code = _prefix(pool.country.trim()).$1;
  return code.isEmpty ? _prefix(pool.title.trim()).$1 : code;
}

String poolCode(ServerPool pool) => _country(pool);

String poolFlag(ServerPool pool) {
  final code = _country(pool);
  if (code.isEmpty) return '🌐';
  return String.fromCharCodes(code.codeUnits.map((n) => 0x1f1e6 + n - 65));
}

String poolLabel(ServerPool pool) {
  final label = pool.title.trim().isEmpty ? pool.country.trim() : pool.title.trim();
  if (label.isEmpty || label.contains('://')) return 'سرور';
  final code = _country(pool);
  final name = _countries[code]?.$1;
  if (name == null) return faDigits(label);
  if (RegExp(r'^[0-9۰-۹٠-٩]').hasMatch(label)) return faDigits('$name $label');
  final (prefix, suffix) = _prefix(label);
  if (prefix != code) return faDigits(label);
  final city = switch (label.substring(0, label.length - suffix.length).toLowerCase()) {
    'new york' => ' - نیویورک',
    'chicago' => ' - شیکاگو',
    _ => '',
  };
  return faDigits('$name$city$suffix');
}

typedef LinkProbe = Future<int?> Function(String link);

// In-memory only. Scores rank routes, never replace the measured UI value.
class _RouteHealth {
  int _good = 0, _bad = 0, _streak = 0;
  double _average = 0, _jitter = 0;
  Duration retryAt = Duration.zero, updated = Duration.zero;

  double record(int? ms, Duration now) {
    updated = now;
    if (ms == null || ms <= 0) {
      _bad++;
      _streak++;
      if (_streak >= 2) {
        const delays = [30, 120, 300];
        retryAt = now + Duration(seconds: delays[min(_streak - 2, 2)]);
      }
    } else {
      _streak = 0;
      retryAt = Duration.zero;
      if (_good++ == 0) {
        _average = ms.toDouble();
      } else {
        _jitter = .65 * _jitter + .35 * (ms - _average).abs();
        _average = .65 * _average + .35 * ms;
      }
    }
    if (_good + _bad > 20) {
      _good = (_good + 1) ~/ 2;
      _bad = (_bad + 1) ~/ 2;
    }
    return .65 * (ms ?? 0) + .35 * _average + .5 * _jitter +
        800 * _bad / (_good + _bad) + 250 * min(_streak, 3);
  }
}

/// One probe per country at a time. A failed country rejoins the back of
/// the queue so that one large pool cannot starve the others.
class ServerCatalog extends ChangeNotifier {
  ServerCatalog({Future<void> Function()? cancelTests, Duration Function()? elapsed})
      : _cancelTests = cancelTests, _elapsed = elapsed;

  final Future<void> Function()? _cancelTests;
  final Duration Function()? _elapsed;
  final _clock = Stopwatch()..start();
  Duration get _now => _elapsed?.call() ?? _clock.elapsed;
  final _history = <(bool, String), _RouteHealth>{};
  final _success = <ServerPool, ({String link, int ms, double score})>{};
  final _failed = <ServerPool>{};
  Completer<void>? _stop;
  Future<void> _cleanup = Future.value();
  bool _disposed = false;

  bool get busy => _stop != null;
  int? latency(ServerPool pool) => _success[pool]?.ms;
  bool failed(ServerPool pool) => _failed.contains(pool);

  bool _eligible(ServerPool pool, String link) =>
      (_history[(pool.residential, link)]?.retryAt ?? Duration.zero) <= _now;

  double _score(ServerPool pool) => _success[pool]?.score ?? double.infinity;

  ServerPool? fastest(List<ServerPool> pools) {
    ServerPool? best;
    for (final pool in pools) {
      if (!pool.quotaExhausted && _success.containsKey(pool) &&
          (best == null || _score(pool) < _score(best))) best = pool;
    }
    return best;
  }

  List<ServerPool> ordered(List<ServerPool> pools) {
    int rank(ServerPool pool) => latency(pool) ?? (failed(pool) ? 0x7fffffff : 0x7ffffffe);
    final items = pools.indexed.toList();
    items.sort((a, b) {
      final delta = rank(a.$2).compareTo(rank(b.$2));
      return delta != 0 ? delta : a.$1.compareTo(b.$1);
    });
    return [for (final item in items) item.$2];
  }

  List<String> preferredLinks(ServerPool pool) {
    if (pool.quotaExhausted) return const [];
    final winner = _success[pool]?.link;
    return <String>{if (winner != null) winner, ...pool.links}
        .where((link) => _eligible(pool, link)).toList(growable: false);
  }

  // One candidate per country in each round. Preserve the measured winner
  // within its country without letting a large subscription fill every slot.
  List<String> automaticLinks(List<ServerPool> pools) {
    final ranked = pools.where((p) => !p.residential && !failed(p)).indexed.toList();
    ranked.sort((a, b) {
      final delta = _score(a.$2).compareTo(_score(b.$2));
      return delta != 0 ? delta : a.$1.compareTo(b.$1);
    });
    final rows = ranked.map((item) => preferredLinks(item.$2).iterator).toList();
    final selected = <String>{};
    while (rows.isNotEmpty && selected.length < 512) {
      rows.removeWhere((it) {
        if (!it.moveNext()) return true;
        if (selected.length < 512) selected.add(it.current);
        return false;
      });
    }
    return selected.toList();
  }

  Future<void> _reap() async {
    try {
      await _cancelTests?.call();
    } catch (_) {
      // Probes from the previous generation are already ineligible.
    }
  }

  void _invalidate() {
    final stop = _stop;
    if (stop == null) return;
    _stop = null;
    stop.complete();
    _cleanup = _cleanup.then((_) => _reap());
  }

  Future<void> cancel() {
    if (busy) {
      _invalidate();
      notifyListeners();
    }
    return _cleanup;
  }

  Future<void> clear({bool keepHistory = false}) {
    _invalidate();
    if (!keepHistory) _history.clear();
    _success.clear();
    _failed.clear();
    if (!_disposed) notifyListeners();
    return _cleanup;
  }

  @override
  void dispose() {
    _disposed = true;
    _invalidate();
    _history.clear();
    _success.clear();
    _failed.clear();
    super.dispose();
  }

  /// For automatic connection, a short settling window after the first
  /// success avoids waiting for every unavailable country. A full refresh
  /// omits this argument and waits for every row.
  Future<ServerPool?> check(List<ServerPool> pools, LinkProbe probe,
      {Duration? settleAfter}) async {
    if (_disposed) return null;
    _invalidate();
    final stop = Completer<void>();
    _stop = stop;
    final rows = pools.toSet().toList(growable: false);
    final work = Queue<({ServerPool pool, Iterator<String> links})>();
    final cutoff = _now - const Duration(minutes: 15);
    _history.removeWhere((_, entry) => entry.updated < cutoff);
    _success.clear();
    _failed.clear();
    for (final pool in rows) {
      final links = pool.connectableLinks.toSet().where((link) => _eligible(pool, link)).iterator;
      if (links.moveNext()) {
        work.add((pool: pool, links: links));
      } else {
        _failed.add(pool);
      }
    }
    notifyListeners();
    await _cleanup;
    if (stop.isCompleted) return null;

    Timer? timer;
    final settled = Completer<void>();
    Future<void> worker() async {
      while (work.isNotEmpty && !stop.isCompleted) {
        final row = work.removeFirst();
        final link = row.links.current;
        int? ms;
        try {
          // The core owns each attempt's deadline and retry budget.
          ms = await probe(link);
        } catch (_) {
          ms = null;
        }
        if (stop.isCompleted) return;
        final key = (row.pool.residential, link);
        final history = _history.remove(key) ?? _RouteHealth();
        if (_history.length >= 2048) _history.remove(_history.keys.first);
        _history[key] = history;
        final score = history.record(ms, _now);
        if (ms != null && ms > 0) {
          _success[row.pool] = (link: link, ms: ms, score: score);
          if (settleAfter != null) {
            timer ??= Timer(settleAfter, () => settled.complete());
          }
        } else if (row.links.moveNext()) {
          work.addLast(row);
          continue;
        } else {
          _failed.add(row.pool);
        }
        notifyListeners();
      }
    }

    final jobs = List.generate(min(4, work.length), (_) => worker());
    try {
      await Future.any<void>([
        stop.future,
        settled.future,
        Future.wait(jobs).then<void>((_) {}),
      ]);
    } finally {
      timer?.cancel();
    }
    if (stop.isCompleted) return null;
    if (settled.isCompleted) {
      _invalidate();
    } else {
      _stop = null;
    }
    final result = fastest(rows);
    notifyListeners();
    return result;
  }
}

// Persian labels from Windows Common/PersianIsoNames.cs, keyed by ISO 3166.
// Additional aliases above cover older API labels and city-only US rows.
const _countries = <String, (String, String, String)>{
  'AD': ('آندورا', 'andorra', 'and'),
  'AE': ('امارات متحده عربی', 'united arab emirates', 'are'),
  'AF': ('افغانستان', 'afghanistan', 'afg'),
  'AG': ('آنتیگوا و باربودا', 'antigua and barbuda', 'atg'),
  'AI': ('آنگیل', 'anguilla', 'aia'),
  'AL': ('آلبانی', 'albania', 'alb'),
  'AM': ('ارمنستان', 'armenia', 'arm'),
  'AO': ('آنگولا', 'angola', 'ago'),
  'AQ': ('جنوبگان', 'antarctica', 'ata'),
  'AR': ('آرژانتین', 'argentina', 'arg'),
  'AS': ('ساموای امریکا', 'american samoa', 'asm'),
  'AT': ('اتریش', 'austria', 'aut'),
  'AU': ('استرالیا', 'australia', 'aus'),
  'AW': ('آروبا', 'aruba', 'abw'),
  'AX': ('جزایر آلاند', 'åland islands', 'ala'),
  'AZ': ('جمهوری آذربایجان', 'azerbaijan', 'aze'),
  'BA': ('بوسنی و هرزگوین', 'bosnia and herzegovina', 'bih'),
  'BB': ('باربادوس', 'barbados', 'brb'),
  'BD': ('بنگلادش', 'bangladesh', 'bgd'),
  'BE': ('بلژیک', 'belgium', 'bel'),
  'BF': ('بورکینافاسو', 'burkina faso', 'bfa'),
  'BG': ('بلغارستان', 'bulgaria', 'bgr'),
  'BH': ('بحرین', 'bahrain', 'bhr'),
  'BI': ('بوروندی', 'burundi', 'bdi'),
  'BJ': ('بنین', 'benin', 'ben'),
  'BL': ('سنت بارتلیمی', 'saint barthélemy', 'blm'),
  'BM': ('برمودا', 'bermuda', 'bmu'),
  'BN': ('برونئی', 'brunei darussalam', 'brn'),
  'BO': ('بولیوی', 'bolivia, plurinational state of', 'bol'),
  'BQ': ('هلند کارائیب', 'bonaire, sint eustatius and saba', 'bes'),
  'BR': ('برزیل', 'brazil', 'bra'),
  'BS': ('باهاما', 'bahamas', 'bhs'),
  'BT': ('بوتان', 'bhutan', 'btn'),
  'BV': ('جزیره بووت', 'bouvet island', 'bvt'),
  'BW': ('بوتسوانا', 'botswana', 'bwa'),
  'BY': ('بلاروس', 'belarus', 'blr'),
  'BZ': ('بلیز', 'belize', 'blz'),
  'CA': ('کانادا', 'canada', 'can'),
  'CC': ('جزایر کوکوس', 'cocos (keeling) islands', 'cck'),
  'CD': ('کنگو کینشاسا', 'congo, the democratic republic of the', 'cod'),
  'CF': ('جمهوری افریقای مرکزی', 'central african republic', 'caf'),
  'CG': ('کنگو برازویل', 'congo', 'cog'),
  'CH': ('سوئیس', 'switzerland', 'che'),
  'CI': ('ساحل عاج', "côte d'ivoire", 'civ'),
  'CK': ('جزایر کوک', 'cook islands', 'cok'),
  'CL': ('شیلی', 'chile', 'chl'),
  'CM': ('کامرون', 'cameroon', 'cmr'),
  'CN': ('چین', 'china', 'chn'),
  'CO': ('کلمبیا', 'colombia', 'col'),
  'CR': ('کاستاریکا', 'costa rica', 'cri'),
  'CU': ('کوبا', 'cuba', 'cub'),
  'CV': ('کیپ ورد', 'cabo verde', 'cpv'),
  'CW': ('کوراسائو', 'curaçao', 'cuw'),
  'CX': ('جزیره کریسمس', 'christmas island', 'cxr'),
  'CY': ('قبرس', 'cyprus', 'cyp'),
  'CZ': ('جمهوری چک', 'czechia', 'cze'),
  'DE': ('آلمان', 'germany', 'deu'),
  'DJ': ('جیبوتی', 'djibouti', 'dji'),
  'DK': ('دانمارک', 'denmark', 'dnk'),
  'DM': ('دومینیک', 'dominica', 'dma'),
  'DO': ('جمهوری دومینیکن', 'dominican republic', 'dom'),
  'DZ': ('الجزایر', 'algeria', 'dza'),
  'EC': ('اکوادر', 'ecuador', 'ecu'),
  'EE': ('استونی', 'estonia', 'est'),
  'EG': ('مصر', 'egypt', 'egy'),
  'EH': ('صحرای غربی', 'western sahara', 'esh'),
  'ER': ('اریتره', 'eritrea', 'eri'),
  'ES': ('اسپانیا', 'spain', 'esp'),
  'ET': ('اتیوپی', 'ethiopia', 'eth'),
  'FI': ('فنلاند', 'finland', 'fin'),
  'FJ': ('فیجی', 'fiji', 'fji'),
  'FK': ('جزایر فالکلند', 'falkland islands (malvinas)', 'flk'),
  'FM': ('میکرونزی', 'micronesia, federated states of', 'fsm'),
  'FO': ('جزایر فارو', 'faroe islands', 'fro'),
  'FR': ('فرانسه', 'france', 'fra'),
  'GA': ('گابون', 'gabon', 'gab'),
  'GB': ('بریتانیا', 'united kingdom', 'gbr'),
  'GD': ('گرانادا', 'grenada', 'grd'),
  'GE': ('گرجستان', 'georgia', 'geo'),
  'GF': ('گویان فرانسه', 'french guiana', 'guf'),
  'GG': ('گرنزی', 'guernsey', 'ggy'),
  'GH': ('غنا', 'ghana', 'gha'),
  'GI': ('جبل‌الطارق', 'gibraltar', 'gib'),
  'GL': ('گروئنلند', 'greenland', 'grl'),
  'GM': ('گامبیا', 'gambia', 'gmb'),
  'GN': ('گینه', 'guinea', 'gin'),
  'GP': ('گوادلوپ', 'guadeloupe', 'glp'),
  'GQ': ('گینه استوایی', 'equatorial guinea', 'gnq'),
  'GR': ('یونان', 'greece', 'grc'),
  'GS': ('جورجیای جنوبی و جزایر ساندویچ جنوبی', 'south georgia and the south sandwich islands', 'sgs'),
  'GT': ('گواتمالا', 'guatemala', 'gtm'),
  'GU': ('گوام', 'guam', 'gum'),
  'GW': ('گینه بیسائو', 'guinea-bissau', 'gnb'),
  'GY': ('گویان', 'guyana', 'guy'),
  'HK': ('هنگ‌کنگ', 'hong kong', 'hkg'),
  'HM': ('جزیره هرد و جزایر مک‌دونالد', 'heard island and mcdonald islands', 'hmd'),
  'HN': ('هندوراس', 'honduras', 'hnd'),
  'HR': ('کرواسی', 'croatia', 'hrv'),
  'HT': ('هاییتی', 'haiti', 'hti'),
  'HU': ('مجارستان', 'hungary', 'hun'),
  'ID': ('اندونزی', 'indonesia', 'idn'),
  'IE': ('ایرلند', 'ireland', 'irl'),
  'IL': ('اسرائیل', 'israel', 'isr'),
  'IM': ('جزیره مان', 'isle of man', 'imn'),
  'IN': ('هند', 'india', 'ind'),
  'IO': ('مستعمره‌های بریتانیا در اقیانوس هند', 'british indian ocean territory', 'iot'),
  'IQ': ('عراق', 'iraq', 'irq'),
  'IR': ('ایران', 'iran, islamic republic of', 'irn'),
  'IS': ('ایسلند', 'iceland', 'isl'),
  'IT': ('ایتالیا', 'italy', 'ita'),
  'JE': ('جرسی', 'jersey', 'jey'),
  'JM': ('جامائیکا', 'jamaica', 'jam'),
  'JO': ('اردن', 'jordan', 'jor'),
  'JP': ('ژاپن', 'japan', 'jpn'),
  'KE': ('کنیا', 'kenya', 'ken'),
  'KG': ('قرقیزستان', 'kyrgyzstan', 'kgz'),
  'KH': ('کامبوج', 'cambodia', 'khm'),
  'KI': ('کیریباتی', 'kiribati', 'kir'),
  'KM': ('کومورو', 'comoros', 'com'),
  'KN': ('سنت کیتس و نویس', 'saint kitts and nevis', 'kna'),
  'KP': ('کره شمالی', "korea, democratic people's republic of", 'prk'),
  'KR': ('کره جنوبی', 'korea, republic of', 'kor'),
  'KW': ('کویت', 'kuwait', 'kwt'),
  'KY': ('جزایر کِیمن', 'cayman islands', 'cym'),
  'KZ': ('قزاقستان', 'kazakhstan', 'kaz'),
  'LA': ('لائوس', "lao people's democratic republic", 'lao'),
  'LB': ('لبنان', 'lebanon', 'lbn'),
  'LC': ('سنت لوسیا', 'saint lucia', 'lca'),
  'LI': ('لیختن‌اشتاین', 'liechtenstein', 'lie'),
  'LK': ('سری‌لانکا', 'sri lanka', 'lka'),
  'LR': ('لیبریا', 'liberia', 'lbr'),
  'LS': ('لسوتو', 'lesotho', 'lso'),
  'LT': ('لیتوانی', 'lithuania', 'ltu'),
  'LU': ('لوکزامبورگ', 'luxembourg', 'lux'),
  'LV': ('لتونی', 'latvia', 'lva'),
  'LY': ('لیبی', 'libya', 'lby'),
  'MA': ('مراکش', 'morocco', 'mar'),
  'MC': ('موناکو', 'monaco', 'mco'),
  'MD': ('مولداوی', 'moldova, republic of', 'mda'),
  'ME': ('مونته‌نگرو', 'montenegro', 'mne'),
  'MF': ('سنت مارتین', 'saint martin (french part)', 'maf'),
  'MG': ('ماداگاسکار', 'madagascar', 'mdg'),
  'MH': ('جزایر مارشال', 'marshall islands', 'mhl'),
  'MK': ('مقدونیه شمالی', 'north macedonia', 'mkd'),
  'ML': ('مالی', 'mali', 'mli'),
  'MM': ('میانمار', 'myanmar', 'mmr'),
  'MN': ('مغولستان', 'mongolia', 'mng'),
  'MO': ('ماکائو', 'macao', 'mac'),
  'MP': ('جزایر ماریانای شمالی', 'northern mariana islands', 'mnp'),
  'MQ': ('مارتینیک', 'martinique', 'mtq'),
  'MR': ('موریتانی', 'mauritania', 'mrt'),
  'MS': ('مونت‌سرات', 'montserrat', 'msr'),
  'MT': ('مالت', 'malta', 'mlt'),
  'MU': ('موریس', 'mauritius', 'mus'),
  'MV': ('مالدیو', 'maldives', 'mdv'),
  'MW': ('مالاوی', 'malawi', 'mwi'),
  'MX': ('مکزیک', 'mexico', 'mex'),
  'MY': ('مالزی', 'malaysia', 'mys'),
  'MZ': ('موزامبیک', 'mozambique', 'moz'),
  'NA': ('نامیبیا', 'namibia', 'nam'),
  'NC': ('کالدونیای جدید', 'new caledonia', 'ncl'),
  'NE': ('نیجر', 'niger', 'ner'),
  'NF': ('جزیره نورفولک', 'norfolk island', 'nfk'),
  'NG': ('نیجریه', 'nigeria', 'nga'),
  'NI': ('نیکاراگوئه', 'nicaragua', 'nic'),
  'NL': ('هلند', 'netherlands', 'nld'),
  'NO': ('نروژ', 'norway', 'nor'),
  'NP': ('نپال', 'nepal', 'npl'),
  'NR': ('نائورو', 'nauru', 'nru'),
  'NU': ('نیوئه', 'niue', 'niu'),
  'NZ': ('نیوزیلند', 'new zealand', 'nzl'),
  'OM': ('عمان', 'oman', 'omn'),
  'PA': ('پاناما', 'panama', 'pan'),
  'PE': ('پرو', 'peru', 'per'),
  'PF': ('پلی‌نزی فرانسه', 'french polynesia', 'pyf'),
  'PG': ('پاپوا گینه نو', 'papua new guinea', 'png'),
  'PH': ('فیلیپین', 'philippines', 'phl'),
  'PK': ('پاکستان', 'pakistan', 'pak'),
  'PL': ('لهستان', 'poland', 'pol'),
  'PM': ('سنت پیر و میکلون', 'saint pierre and miquelon', 'spm'),
  'PN': ('پیتکایرن', 'pitcairn', 'pcn'),
  'PR': ('پورتو ریکو', 'puerto rico', 'pri'),
  'PS': ('فلسطین', 'palestine, state of', 'pse'),
  'PT': ('پرتغال', 'portugal', 'prt'),
  'PW': ('پالائو', 'palau', 'plw'),
  'PY': ('پاراگوئه', 'paraguay', 'pry'),
  'QA': ('قطر', 'qatar', 'qat'),
  'RE': ('ریونیون', 'réunion', 'reu'),
  'RO': ('رومانی', 'romania', 'rou'),
  'RS': ('صربستان', 'serbia', 'srb'),
  'RU': ('روسیه', 'russian federation', 'rus'),
  'RW': ('رواندا', 'rwanda', 'rwa'),
  'SA': ('عربستان سعودی', 'saudi arabia', 'sau'),
  'SB': ('جزایر سلیمان', 'solomon islands', 'slb'),
  'SC': ('سیشل', 'seychelles', 'syc'),
  'SD': ('سودان', 'sudan', 'sdn'),
  'SE': ('سوئد', 'sweden', 'swe'),
  'SG': ('سنگاپور', 'singapore', 'sgp'),
  'SH': ('سنت هلن', 'saint helena, ascension and tristan da cunha', 'shn'),
  'SI': ('اسلوونی', 'slovenia', 'svn'),
  'SJ': ('اسوالبارد و جان ماین', 'svalbard and jan mayen', 'sjm'),
  'SK': ('اسلواکی', 'slovakia', 'svk'),
  'SL': ('سیرالئون', 'sierra leone', 'sle'),
  'SM': ('سان مارینو', 'san marino', 'smr'),
  'SN': ('سنگال', 'senegal', 'sen'),
  'SO': ('سومالی', 'somalia', 'som'),
  'SR': ('سورینام', 'suriname', 'sur'),
  'SS': ('سودان جنوبی', 'south sudan', 'ssd'),
  'ST': ('سائو تومه و پرینسیپه', 'sao tome and principe', 'stp'),
  'SV': ('السالوادور', 'el salvador', 'slv'),
  'SX': ('سینت مارتن', 'sint maarten (dutch part)', 'sxm'),
  'SY': ('سوریه', 'syrian arab republic', 'syr'),
  'SZ': ('سوازیلند', 'eswatini', 'swz'),
  'TC': ('جزایر ترک و کایکوس', 'turks and caicos islands', 'tca'),
  'TD': ('چاد', 'chad', 'tcd'),
  'TF': ('مستعمره‌های جنوبی فرانسه', 'french southern territories', 'atf'),
  'TG': ('توگو', 'togo', 'tgo'),
  'TH': ('تایلند', 'thailand', 'tha'),
  'TJ': ('تاجیکستان', 'tajikistan', 'tjk'),
  'TK': ('توکلائو', 'tokelau', 'tkl'),
  'TL': ('تیمور شرقی', 'timor-leste', 'tls'),
  'TM': ('ترکمنستان', 'turkmenistan', 'tkm'),
  'TN': ('تونس', 'tunisia', 'tun'),
  'TO': ('تونگا', 'tonga', 'ton'),
  'TR': ('ترکیه', 'türkiye', 'tur'),
  'TT': ('ترینیداد و توباگو', 'trinidad and tobago', 'tto'),
  'TV': ('تووالو', 'tuvalu', 'tuv'),
  'TW': ('تایوان', 'taiwan, province of china', 'twn'),
  'TZ': ('تانزانیا', 'tanzania, united republic of', 'tza'),
  'UA': ('اوکراین', 'ukraine', 'ukr'),
  'UG': ('اوگاندا', 'uganda', 'uga'),
  'UM': ('جزایر کوچک دورافتاده ایالات متحده', 'united states minor outlying islands', 'umi'),
  'US': ('آمریکا', 'united states', 'usa'),
  'UY': ('اوروگوئه', 'uruguay', 'ury'),
  'UZ': ('ازبکستان', 'uzbekistan', 'uzb'),
  'VA': ('واتیکان', 'holy see (vatican city state)', 'vat'),
  'VC': ('سنت وینسنت و گرنادین', 'saint vincent and the grenadines', 'vct'),
  'VE': ('ونزوئلا', 'venezuela, bolivarian republic of', 'ven'),
  'VG': ('جزایر ویرجین بریتانیا', 'virgin islands, british', 'vgb'),
  'VI': ('جزایر ویرجین ایالات متحده', 'virgin islands, u.s.', 'vir'),
  'VN': ('ویتنام', 'viet nam', 'vnm'),
  'VU': ('وانواتو', 'vanuatu', 'vut'),
  'WF': ('والیس و فیوتونا', 'wallis and futuna', 'wlf'),
  'WS': ('ساموا', 'samoa', 'wsm'),
  'YE': ('یمن', 'yemen', 'yem'),
  'YT': ('مایوت', 'mayotte', 'myt'),
  'ZA': ('آفریقای جنوبی', 'south africa', 'zaf'),
  'ZM': ('زامبیا', 'zambia', 'zmb'),
  'ZW': ('زیمبابوه', 'zimbabwe', 'zwe'),
};
