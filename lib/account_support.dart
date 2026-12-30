import 'dart:math';

String _persian(Object value) => value.toString().replaceAllMapped(
    RegExp('[0-9]'), (m) => '۰۱۲۳۴۵۶۷۸۹'[int.parse(m[0]!)]);

// Start of the Persian year in March, following K. M. Borkowski's break years.
// https://www.astro.uni.torun.pl/~kb/Papers/EMP/PersianC-EMP.htm
DateTime _newYear(int year) {
  const edges = [-61, 9, 38, 199, 426, 686, 756, 818, 1111, 1181, 1210,
    1635, 2060, 2097, 2192, 2262, 2324, 2394, 2456, 3178];
  var leaps = -14;
  var start = edges.first;
  for (final end in edges.skip(1)) {
    final span = end - start;
    if (year < end) {
      final offset = year - start;
      leaps += offset ~/ 33 * 8 + (offset % 33 + 3) ~/ 4;
      if (span % 33 == 4 && end - year == 4) leaps++;
      break;
    }
    leaps += span ~/ 33 * 8 + span % 33 ~/ 4;
    start = end;
  }
  final gy = year + 621;
  final gregorian = gy ~/ 4 - (gy ~/ 100 + 1) * 3 ~/ 4 - 150;
  return DateTime.utc(gy, 3, 20 + leaps - gregorian);
}

/// Account timestamps use Tehran UTC+03:30 irrespective of the machine's zone.
String jalaliTehran(DateTime instant) {
  final t = instant.toUtc().add(const Duration(minutes: 210));
  final date = DateTime.utc(t.year, t.month, t.day);
  var year = t.year - 621;
  if (year < 1 || year > 3177) return '—';
  if (date.isBefore(_newYear(year))) year--;
  final offset = date.difference(_newYear(year)).inDays;
  final month = offset < 186 ? offset ~/ 31 + 1 : (offset - 186) ~/ 30 + 7;
  final day = 1 + (offset < 186 ? offset % 31 : (offset - 186) % 30);
  return _persian([year, month, day].map((n) => n.toString().padLeft(2, '0')).join('/'));
}

class ResidentialUsage {
  const ResidentialUsage._(this.usedBytes, this.totalBytes);
  final int usedBytes;
  // A null limit represents an explicitly unlimited plan. A missing or
  // malformed header is represented by a null ResidentialUsage instead.
  final int? totalBytes;
  bool get exhausted => totalBytes != null && usedBytes >= totalBytes!;
  int? get remainingBytes => totalBytes == null ? null : max(0, totalBytes! - usedBytes);
  double? get fraction => totalBytes == null ? null : min(1.0, usedBytes / totalBytes!);
  double get remainingFraction => 1.0 - (fraction ?? 0.0);

  static String _amount(int? bytes) {
    if (bytes == null) return 'نامحدود';
    final gib = bytes >= 1073741824;
    final value = bytes / (gib ? 1073741824 : 1048576);
    final number = bytes > 0 && value < 0.01 ? 'کمتر از ۰٫۰۱' :
        _persian(value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')).replaceAll('.', '٫');
    return '$number ' + (gib ? 'گیگابایت' : 'مگابایت');
  }

  String get usedLabel => _amount(usedBytes);
  String get totalLabel => _amount(totalBytes);
  String get remainingLabel => _amount(remainingBytes);
  String get label => 'مصرف خانگی $usedLabel از $totalLabel';

  static ResidentialUsage? parse(String? header) {
    if (header == null || header.length > 4096) return null;
    final fields = <String, int>{};
    for (final pair in header.split(';')) {
      if (pair.trim().isEmpty) continue;
      final parts = pair.split('=');
      if (parts.length != 2) return null;
      final key = parts.first.trim().toLowerCase();
      if (!const {'upload', 'download', 'total'}.contains(key)) continue;
      final raw = parts.last.trim();
      if (fields.containsKey(key) || !RegExp(r'^[0-9]+$').hasMatch(raw)) return null;
      final value = int.tryParse(raw);
      if (value == null || value < 0) return null;
      fields[key] = value;
    }
    if (fields.length != 3) return null;
    final up = fields['upload']!, down = fields['download']!, total = fields['total']!;
    const maximum = 0x7fffffffffffffff;
    return ResidentialUsage._(up > maximum - down ? maximum : up + down, total == 0 ? null : total);
  }
}

/// Accept only settings returned by the authenticated service over HTTPS.
/// Never follow credentials, local links or custom URL schemes from a reply.
Uri? renewalLink(Object? settings) {
  if (settings is! Map) return null;
  final setting = settings['setting'];
  if (setting is! Map) return null;
  final text = setting['shop_url'];
  if (text is! String || text.length > 2048 || RegExp(r'[\s\\\x00-\x1f\x7f]').hasMatch(text)) {
    return null;
  }
  final uri = Uri.tryParse(text);
  if (uri == null || !uri.isScheme('https') || uri.userInfo.isNotEmpty ||
      uri.port != 443 || uri.hasFragment || uri.authority.contains('@') ||
      !RegExp(r'^[a-z0-9.-]+$').hasMatch(uri.host)) return null;
  const shops = {'ir-speedy.online', 'irspeedy.us', 'irspeedy.com', 'irspeedy.ir'};
  if (shops.any((site) => uri.host == site || uri.host.endsWith('.$site'))) return uri;
  if (uri.host == 't.me' && uri.pathSegments.isNotEmpty &&
      RegExp(r'^(?:digi|ir)speedy(?:_?bot)?$', caseSensitive: false)
          .hasMatch(uri.pathSegments.first)) return uri;
  return null;
}
