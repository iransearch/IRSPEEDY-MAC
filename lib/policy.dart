import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const shieldOptions = {
  'google-ads': 'تبلیغات گوگل',
  'category-ads-all': 'تبلیغات عمومی',
  'category-porn': 'محتوای بزرگسالان',
  'social': 'شبکه‌های اجتماعی',
  'category-cryptocurrency': 'رمزارزها',
  'category-gambling': 'شرط‌بندی',
  'phishing': 'صفحات جعلی',
  'malware': 'بدافزار',
};

List<String> parseDestinations(String text) {
  final entries = <String>{};
  for (final raw in text.split(RegExp(r'[\s،,]+'))) {
    if (raw.isEmpty) continue;
    final value = raw.toLowerCase();
    if (value.length > 253 || value.contains('%')) throw const FormatException();
    final parts = value.split('/');
    final ip = InternetAddress.tryParse(parts.first);
    if (ip != null) {
      final full = ip.type == InternetAddressType.IPv4 ? 32 : 128;
      final prefix = parts.length == 1 ? full : int.tryParse(parts.last);
      if (parts.length > 2 || prefix == null || prefix <= 0 || prefix > full) {
        throw const FormatException();
      }
      final bytes = Uint8List.fromList(ip.rawAddress);
      for (int i = 0; i < bytes.length; i++) {
        bytes[i] &= (255 << (8 - (prefix - i * 8).clamp(0, 8).toInt())) & 255;
      }
      entries.add(InternetAddress.fromRawAddress(bytes).address + '/$prefix');
    } else {
      final labels = value.split('.');
      if (labels.length < 2 || RegExp(r'^\d+$').hasMatch(labels.last) ||
          labels.any((label) => !RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(label))) {
        throw const FormatException();
      }
      entries.add(value);
    }
    if (entries.length > 256) throw const FormatException();
  }
  return entries.toList(growable: false);
}

bool validBundle(String path) =>
    path.startsWith('/') &&
    utf8.encode(path).length <= 1024 && !RegExp(r'[\x00-\x1f\x7f]').hasMatch(path) &&
    !path.substring(1).split('/').any((part) => part.isEmpty || part == '.' || part == '..');

class RoutePreferences {
  const RoutePreferences({this.apps = const [], this.split = false,
    this.direct = const [], this.vpn = const [], this.shield = const [],
    this.gaming = false, this.smart = false, this.reconnect = true});

  final List<String> apps, direct, vpn, shield;
  final bool split, gaming, smart, reconnect;
  bool get requiresTunnel => split || gaming;

  factory RoutePreferences.parse(String text) {
    final json = jsonDecode(text) as Map<String, dynamic>;
    List<String> values(String key) => (json[key] as List? ?? const []).cast<String>().toSet().toList();
    final apps = values('apps'), shield = values('shield');
    final direct = parseDestinations(values('direct').join('\n'));
    final vpn = parseDestinations(values('vpn').join('\n'));
    final split = json['split'] == true, gaming = json['gaming'] == true;
    if (apps.length > 128 || !apps.every(validBundle) || !shield.every(shieldOptions.containsKey) ||
        (split && (gaming || apps.isEmpty)) || vpn.any(direct.contains)) {
      throw const FormatException();
    }
    return RoutePreferences(apps: apps, split: split, direct: direct, vpn: vpn,
        shield: shield, smart: json['smart'] == true, gaming: gaming, reconnect: json['reconnect'] != false);
  }

  String save() => jsonEncode({
    'apps': apps, 'direct': direct, 'vpn': vpn, 'split': split, 'gaming': gaming,
    'smart': smart, 'shield': shield, 'reconnect': reconnect,
  });

  // Keys and subscriptions only travel through the live connection channel.
  Map<String, dynamic> policy(List<String> aiLinks, Sharing? sharing, {bool perApp = false}) => {
    if (perApp) 'perApp': true,
    'apps': split || perApp ? apps : <String>[], 'direct': direct, 'vpn': vpn,
    'shield': shield, 'smart': smart, 'gaming': gaming,
    if (smart) 'ai': aiLinks.take(256).toList(),
    if (sharing != null && sharing.hotspot) 'hotspot': sharing.network.address,
    if (sharing != null && !sharing.hotspot) 'share': {
      'address': sharing.network.address, 'port': sharing.port,
      'user': Sharing.user, 'password': sharing.password,
    },
  };
}

bool privateAddress(InternetAddress address) {
  final b = address.rawAddress;
  return b.length == 4 && (b[0] == 10 || b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
      b[0] == 192 && b[1] == 168);
}

class LocalNetwork {
  const LocalNetwork(this.name, this.address, this.index);
  final String name, address;
  final int index;
  bool get bridge => RegExp(r'^bridge1[0-9]{2}$').hasMatch(name);
  static Future<List<LocalNetwork>> available() async {
    final adapters = await NetworkInterface.list(type: InternetAddressType.IPv4);
    return [
      for (final adapter in adapters)
        if (RegExp(r'^(en\d+|bridge1[0-9]{2})$').hasMatch(adapter.name))
          for (final address in adapter.addresses)
            if (privateAddress(address)) LocalNetwork(adapter.name, address.address, adapter.index)
    ];
  }
  Future<bool> present() async {
    try {
      return (await available()).any((n) => n.name == name && n.index == index && n.address == address);
    } catch (_) {
      return false;
    }
  }
}

class Sharing {
  Sharing(this.network, {required this.hotspot, this.port = 10888}) {
    if (hotspot && !network.bridge || !privateAddress(InternetAddress(network.address)) ||
        port < 1024 || port > 65535) throw const FormatException();
  }
  final LocalNetwork network;
  final bool hotspot;
  final int port;
  static const user = 'irspeedy';
  late final String password = _randomPassword();
  String get command => 'SHARE ' + jsonEncode({
    'address': network.address, 'port': port, 'user': user, 'password': password,
  });
  String get qr => 'socks5://$user:$password@' + network.address + ':$port';

  static String _randomPassword() {
    final random = Random.secure();
    return base64UrlEncode(List.generate(15, (_) => random.nextInt(256)));
  }
}

class Traffic {
  const Traffic(this.up, this.down, this.failures, this.hotspotFlows);
  static const zero = Traffic(0, 0, 0, 0);
  final int up, down, failures, hotspotFlows;
  static Traffic? parse(String line) {
    if (line.length > 120 || !RegExp(r'^STATS \d+ \d+ \d+ \d+$').hasMatch(line)) return null;
    final numbers = line.split(' ').skip(1).map(int.tryParse).toList();
    if (numbers.contains(null)) return null;
    return Traffic(numbers[0]!, numbers[1]!, numbers[2]!, numbers[3]!);
  }
  Traffic plus(Traffic delta) => Traffic(up + delta.up, down + delta.down,
      delta.failures, hotspotFlows + delta.hotspotFlows);
}
