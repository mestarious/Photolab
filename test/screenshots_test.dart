// Renders real app screens to screenshots/*.png.
// Run: SHOTS=<fonts dir> PHOTO=<sample.jpg> flutter test test/screenshots_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photolab/editor.dart';
import 'package:photolab/main.dart';
import 'package:photolab/models.dart';
import 'package:photolab/render.dart';
import 'package:photolab/tools.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

final fontsDir = Platform.environment['SHOTS'];
final photoPath = Platform.environment['PHOTO'];
final tmp = Directory.systemTemp.createTempSync('shots');

class FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationDocumentsPath() async => tmp.path;
  @override
  Future<String?> getTemporaryPath() async => tmp.path;
}

Future<void> loadFont(String family, String path) async {
  final l = FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
  await l.load();
}

Doc defaultDoc() => Doc(1080, 1080, bgColor: const Color(0xFFB5BF84), bgGradientEnd: const Color(0xFF3E6467))
  ..layers = [Layer(kind: LayerKind.text, name: 'Text', text: 'New Text', font: 'Raleway', x: 540, y: 540, fontSize: 120)];

Doc posterDoc() {
  final d = Doc(1080, 1080, bgImageId: putImage(File(photoPath!).readAsBytesSync()))..adjust.vignette = .45;
  d.layers = [
    Layer(kind: LayerKind.text, text: 'PHOTOLAB', font: 'Anton', x: 540, y: 250, fontSize: 190,
        color: const Color(0xFFFFE082), gradientEnd: const Color(0xFFB8860B), depth: 22, depthColor: const Color(0xFF6D4C00),
        strokeWidth: 3, strokeColor: const Color(0xFF3E2723), shadowBlur: 30, shadowDy: 20, shadowColor: Colors.black54),
    Layer(kind: LayerKind.text, text: 'summer vibes', font: 'Lobster', x: 540, y: 560, fontSize: 110, curve: -40,
        shadowBlur: 12, shadowColor: Colors.black87),
    Layer(kind: LayerKind.text, text: 'REFLECT', font: 'Montserrat', bold: true, x: 540, y: 850, fontSize: 110,
        reflection: .5, reflectionGap: 4, letterSpacing: 10),
    Layer(kind: LayerKind.shape, shape: ShapeKind.star, x: 150, y: 560, width: 170, height: 170,
        color: const Color(0xFFFFC107), shadowBlur: 20, shadowColor: Colors.black54, strokeWidth: 5, strokeColor: Colors.white),
    Layer(kind: LayerKind.shape, shape: ShapeKind.heart, x: 930, y: 560, width: 150, height: 140,
        color: const Color(0xFFE91E63), gradientEnd: const Color(0xFF880E4F), shadowBlur: 14, shadowColor: Colors.black54),
  ];
  return d;
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    PathProviderPlatform.instance = FakePaths();
    final cache = '${Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter'}/bin/cache/artifacts/material_fonts';
    await loadFont('Roboto', '$cache/Roboto-Regular.ttf');
    customFonts.add('Roboto'); // the test engine has no system font to fall back on
    await loadFont('MaterialIcons', '$cache/MaterialIcons-Regular.otf');
    for (final f in Directory(fontsDir ?? '.').listSync().whereType<File>().where((f) => f.path.endsWith('.ttf'))) {
      final fam = f.uri.pathSegments.last.replaceAll('.ttf', '');
      await loadFont(fam, f.path);
      customFonts.add(fam); // use the local file instead of fetching from Google
    }
  });

  final skip = fontsDir == null || photoPath == null;

  Future<void> phone(WidgetTester t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(milliseconds: 400));
    }
  }

  Widget app(Widget home) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          colorSchemeSeed: const Color(0xFF00BCD4),
          scaffoldBackgroundColor: const Color(0xFF1A1D21),
          appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF1F2328)),
        ),
        home: home,
      );

  Future<void> shot(WidgetTester t, String name) async {
    await settle(t);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('../screenshots/$name.png'));
  }

  Future<void> selectLayer(WidgetTester t, String title) async {
    await t.tap(find.byIcon(Icons.layers));
    await t.pumpAndSettle();
    await t.tap(find.text(title).last);
    await t.pumpAndSettle();
  }

  Future<void> tool(WidgetTester t, String label) async {
    final strip = find.byType(ListView).last;
    final f = find.descendant(of: strip, matching: find.text(label));
    // The strip builds lazily, so scroll until the tool exists.
    await t.scrollUntilVisible(f, 150, scrollable: find.descendant(of: strip, matching: find.byType(Scrollable)).first);
    await t.pumpAndSettle();
    await t.tap(f.first);
    await t.pump();
  }

  testWidgets('01 home', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(const HomeScreen()));
    await shot(t, '01_home');
  });

  testWidgets('02 editor text tools', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(defaultDoc())));
    await settle(t);
    await selectLayer(t, 'New Text');
    await shot(t, '02_editor_text');
  });

  testWidgets('03 styles', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(defaultDoc())));
    await t.tap(find.byIcon(Icons.style));
    await shot(t, '03_styles');
  });

  testWidgets('04 3D text', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(posterDoc())));
    await settle(t);
    await selectLayer(t, 'PHOTOLAB');
    await tool(t, '3D text');
    await shot(t, '04_3d_text');
  });

  testWidgets('05 curved text', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(posterDoc())));
    await settle(t);
    await selectLayer(t, 'summer vibes');
    await tool(t, 'Curve');
    await shot(t, '05_curve');
  });

  testWidgets('06 reflection', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(posterDoc())));
    await settle(t);
    await selectLayer(t, 'REFLECT');
    await tool(t, 'Reflection');
    await shot(t, '06_reflection');
  });

  testWidgets('07 shapes', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(posterDoc())));
    await settle(t);
    await selectLayer(t, 'Shape: star');
    await tool(t, 'Shadow');
    await shot(t, '07_shape_shadow');
  });

  testWidgets('08 elements', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(defaultDoc())));
    await t.tap(find.byIcon(Icons.interests));
    await shot(t, '08_elements');
  });

  testWidgets('09 effects filters', skip: skip, (t) async {
    await phone(t);
    final d = posterDoc()..adjust.filter = 'Vintage';
    await t.pumpWidget(app(EditorScreen(d)));
    await t.tap(find.byIcon(Icons.auto_fix_normal));
    await t.pump();
    await tool(t, 'Filters');
    await shot(t, '09_filters');
  });

  testWidgets('10 background', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(defaultDoc())));
    await t.tap(find.byIcon(Icons.wallpaper));
    await t.pump();
    await tool(t, 'Color');
    await shot(t, '10_background');
  });

  testWidgets('11 layers', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(posterDoc())));
    await settle(t);
    await t.tap(find.byIcon(Icons.layers));
    await t.pumpAndSettle();
    await shot(t, '11_layers');
  });

  testWidgets('12 menu', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EditorScreen(defaultDoc())));
    await t.tap(find.byIcon(Icons.more_vert));
    await t.pumpAndSettle();
    await shot(t, '12_menu');
  });

  testWidgets('13 perspective', skip: skip, (t) async {
    await phone(t);
    final d = defaultDoc();
    d.layers.first
      ..font = 'Bungee'
      ..text = 'WARP'
      ..fontSize = 200
      ..color = const Color(0xFF4DD0E1)
      ..innerBlur = 10
      ..innerDx = 6
      ..innerDy = 6
      ..persp = [0, .15, 0, -.2, 0, .2, 0, -.15];
    await t.pumpWidget(app(EditorScreen(d)));
    await settle(t);
    await selectLayer(t, 'WARP');
    await tool(t, 'Perspective');
    await shot(t, '13_perspective');
  });

  testWidgets('14 background eraser', skip: skip, (t) async {
    await phone(t);
    await t.pumpWidget(app(EraserScreen(File(photoPath!).readAsBytesSync())));
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future.delayed(const Duration(seconds: 1)));
      await t.pump();
    }
    await shot(t, '14_eraser');
  });
}
