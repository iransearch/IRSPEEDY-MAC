import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:irspeedy_mac/account.dart';
import 'package:irspeedy_mac/catalog.dart';
import 'package:irspeedy_mac/floating.dart';
import 'package:irspeedy_mac/floating_data.dart';
import 'package:irspeedy_mac/policy.dart';

void main() {
  testWidgets('capture production widget at 2x with measured local traffic', (tester) async {
    final root = GlobalKey();
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(560,296);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final vazir = FontLoader('Vazirmatn');
      for (final weight in ['Regular','Medium','SemiBold','Bold','ExtraBold']) {
        final bytes = await File('branding/Vazirmatn-$weight.ttf').readAsBytes();
        vazir.addFont(Future.value(ByteData.sublistView(bytes)));
      }
      await vazir.load();
      final icons = FontLoader('MaterialIcons');
      final font = await File(Platform.environment['ICON_FONT']!).readAsBytes();
      icons.addFont(Future.value(ByteData.sublistView(font)));
      await icons.load();
    });

    const channel = MethodChannel('com.irspeedy.client.mac/floating');
    final messenger = tester.binding.defaultBinaryMessenger;
    // Locations and latency fixtures from the dashboard test. Traffic is
    // real loopback payload, replayed through the production STATS decoder.
    const pools = [
      ServerPool(id:'de',title:'Germany 1',country:'DE',links:['de']),
      ServerPool(id:'tr',title:'Turkey',country:'TR',links:['tr']),
      ServerPool(id:'nl',title:'Netherlands',country:'NL',links:['nl']),
      ServerPool(id:'it',title:'Italy',country:'IT',links:['it']),
      ServerPool(id:'gb',title:'United Kingdom',country:'GB',links:['gb']),
    ];
    final catalog = ServerCatalog();
    addTearDown(catalog.dispose);
    await catalog.check(pools, (key) async => const {'de':89,'tr':72,'nl':108,'it':123,'gb':135}[key]);
    final traffic = FloatingRates();
    final samples = jsonDecode(File('traffic.json').readAsStringSync()) as List;
    for (final sample in samples) {
      traffic.sample(Traffic.parse(sample[1])!, Duration(microseconds:sample[0]));
    }
    expect(traffic.values()['up'], hasLength(25));
    final data = <String,dynamic>{
      'current':floatingRow(pools[0],catalog,0),'selected':0,'version':1,
      'rows':[{'index':-1,'title':'انتخاب هوشمند','code':'','enabled':true},
        for(final pool in catalog.ordered(pools)) floatingRow(pool, catalog, pools.indexOf(pool))],
      'mode':'tunnel','theme':'dark','phase':'connected','power':true,'change':true,
      'online':true,'seconds':(samples.last[0] as int)~/1000000,'proxy':true,...traffic.values(),
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method=='ready') return {'data':data,'options':{}};
      if (call.method=='layout') {
        final page = call.arguments['page'];
        tester.view.physicalSize = page=='bubble'?const Size(152,152):
          page=='compact'?const Size(560,296):const Size(560,692);
      }
      if (call.method=='picker') return true;
      return null;
    });
    addTearDown(()=>messenger.setMockMethodCallHandler(channel,null));
    Future<void> settle() async {
      await tester.pumpAndSettle();
      await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:330)));
      await tester.pumpAndSettle();
    }
    Future<void> save(String name) async {
      await settle();
      final count = name == 'Options' ? 0 : name == 'Servers' ? 5 : 1;
      for (var i = 0; i < 100; ++i) {
        final images = tester.widgetList<RawImage>(find.byType(RawImage)).toList();
        if (images.length >= count && images.every((x) => x.image != null)) break;
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 35)));
        await tester.pump(const Duration(milliseconds: 35));
      }
      await tester.pump(const Duration(milliseconds: 360));
      print('Decoded images for $name');
      expect(tester.takeException(),isNull);
      final icons = tester.widgetList<RawImage>(find.byType(RawImage));
      if (!name.contains('Options')) {
        expect(icons.length, greaterThanOrEqualTo(count));
        expect(icons.every((x)=>x.image!=null),isTrue);
      }
      final box = root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await box.toImage(pixelRatio:2);
        expect(image.width, tester.view.physicalSize.width);
        expect(image.height, tester.view.physicalSize.height);
        final data = (await image.toByteData(format:ui.ImageByteFormat.png))!;
        await File('captures/IRSPEEDY-1.2.17-$name-2x.png').writeAsBytes(data.buffer.asUint8List());
        image.dispose();
      });
    }
    await tester.pumpWidget(RepaintBoundary(key:root,child:const FloatingWindow()));
    await save('Connected');
    await tester.tap(find.byKey(const ValueKey('widget-server')));
    await save('Servers');
    await tester.tap(find.byTooltip('بازگشت'));
    await settle();
    await tester.tap(find.byTooltip('جمع کردن ویجت'));
    await save('Bubble');
    await tester.tap(find.byKey(const ValueKey('widget-bubble')));
    await settle();
    await tester.tap(find.byTooltip('تنظیمات ویجت'));
    await save('Options');
    await tester.tap(find.text('ظاهر تیره'));
    await settle();
    await tester.tap(find.text('انجام شد'));
    await save('Light');
    await messenger.handlePlatformMessage(channel.name,channel.codec.encodeMethodCall(MethodCall(
      'update',{...data,'phase':'idle','seconds':0,'up':[],'down':[]})),(_){});
    await save('Idle');
  });
}
