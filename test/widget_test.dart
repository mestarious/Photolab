import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photolab/editor.dart';
import 'package:photolab/main.dart';
import 'package:photolab/models.dart';
import 'package:photolab/presets.dart';
import 'package:photolab/render.dart';
import 'package:photolab/storage.dart';
import 'package:photolab/tools.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

final tmp = Directory.systemTemp.createTempSync('photolab');

class FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationDocumentsPath() async => tmp.path;
  @override
  Future<String?> getTemporaryPath() async => tmp.path;
}

Future<Uint8List> pngOf(int w, int h) async {
  final r = ui.PictureRecorder();
  Canvas(r).drawColor(Colors.red, BlendMode.src);
  final im = await r.endRecording().toImage(w, h);
  return (await im.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

Layer fancyText() => Layer(
  kind: LayerKind.text,
  text: 'Hello\nWorld',
  font: '',
  x: 200,
  y: 200,
  strokeWidth: 3,
  shadowBlur: 6,
  shadowDx: 4,
  depth: 8,
  gradientEnd: Colors.red,
  innerBlur: 4,
  innerDx: 2,
  emboss: .5,
  floorShadow: .5,
  reflection: .4,
  bgColor: Colors.black26,
  persp: [.1, 0, -.1, 0, 0, 0, 0, 0],
);

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    PathProviderPlatform.instance = FakePaths();
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));

  test('custom ratio gives a usable canvas', () {
    expect(sizeForRatio(5, 7), const Size(1080, 1512));
    expect(sizeForRatio(16, 9), const Size(1920, 1080));
    final wide = sizeForRatio(10, 1);
    expect(wide, const Size(4096, 410)); // long side capped
    expect(validCanvas(sizeForRatio(1000, 1).width, sizeForRatio(1000, 1).height), isFalse);
  });

  test('erased pixels have no color left in the preview', () {
    expect(premultiply(Uint8List.fromList([200, 100, 50, 0, 200, 100, 50, 255])), [0, 0, 0, 0, 200, 100, 50, 255]);
  });

  test('Arabic-script text reads right to left', () {
    expect(
      [isRtl('سلام دنیا'), isRtl('123 سلام'), isRtl('Hello سلام'), isRtl('😀 hi'), isRtl('नमस्ते')],
      [true, true, false, false, false],
    );
  });

  test('re-saving a project keeps used images and drops unused ones', () async {
    final a = putImage(Uint8List.fromList([1])), b = putImage(Uint8List.fromList([2]));
    final d = Doc(100, 100, bgImageId: a);
    final id = await saveProject(d, null);
    d.bgImageId = b;
    d.bgFit = BgFit.blur;
    await saveProject(d, null, id: id);
    final files = Directory('${tmp.path}/projects/$id').listSync().map((f) => f.uri.pathSegments.last).toSet();
    expect(files, {'img_$b', 'project.json'});
    await duplicateProject(id);
    expect((await listProjects()).length, 2);
    releaseImages({});
    expect(imageStore, isEmpty);
    expect((await loadProject(id)).bgFit, BgFit.blur);
    expect(imageStore[b], [2]);
  });

  test('project file with a path as image id is rejected', () {
    final j = {
      'format': 'photolab',
      'doc': Doc(10, 10, bgImageId: '../../x').toJson(),
      'images': {'../../x': 'AQ=='},
    };
    expect(() => importProjectFile(utf8.encode(jsonEncode(j))), throwsFormatException);
  });

  testWidgets('loadScaled: small PNG untouched, big one shrunk, undecodable one throws', (t) async {
    await t.runAsync(() async {
      final small = await pngOf(30, 20);
      expect((await loadScaled(small)).$1, same(small));
      expect((await loadScaled(await pngOf(300, 150), maxSide: 100)).$2, const Size(100, 50));
      await expectLater(loadScaled(Uint8List.fromList([1, 2, 3])), throwsA(anything));
    });
  });

  testWidgets('new canvas with a custom ratio', (t) async {
    await t.pumpWidget(const MaterialApp(home: HomeScreen()));
    await t.tap(find.text('New canvas'));
    await t.pumpAndSettle();
    await t.tap(find.text('Custom size or ratio…'));
    await t.pumpAndSettle();
    await t.tap(find.text('Ratio'));
    await t.pump();
    await t.enterText(find.byType(TextField).first, '0');
    await t.pump();
    expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Apply')).onPressed, isNull);
    await t.enterText(find.byType(TextField).first, '2,5');
    await t.enterText(find.byType(TextField).last, '1');
    await t.pump();
    expect(find.text('2700 × 1080 px'), findsOneWidget);
    await t.tap(find.text('Apply'));
    await t.pumpAndSettle();
    expect(t.widget<EditorScreen>(find.byType(EditorScreen)).doc.width, 2700);
    // Back from full screen returns to the editor, not to the home screen.
    await t.tap(find.byIcon(Icons.more_vert));
    await t.pumpAndSettle();
    await t.tap(find.text('Full screen preview'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byTooltip('Layers'), findsOneWidget);
  });

  testWidgets('drawing nothing leaves no empty layer; undo counts as an unsaved change', (t) async {
    final d = Doc(400, 400);
    await t.pumpWidget(MaterialApp(home: EditorScreen(d)));
    await t.tap(find.byIcon(Icons.interests));
    await t.pump();
    await t.tap(find.text('Draw'));
    await t.pump();
    expect(d.layers.length, 1);
    await t.tap(find.text('Done'));
    await t.pump();
    expect(d.layers, isEmpty);
    await t.tap(find.text('Line'));
    await t.pump();
    await t.tap(find.byIcon(Icons.undo));
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Save changes?'), findsOneWidget);
    await t.tap(find.text('Discard'));
    await t.pumpAndSettle();
  });

  testWidgets('every background fit and image look renders', (t) async {
    final id = putImage((await t.runAsync(() => pngOf(40, 20)))!);
    for (final f in BgFit.values) {
      final d = Doc(100, 200, bgImageId: id)
        ..bgFit = f
        ..layers = [
          Layer(kind: LayerKind.image, imageId: id, imageWidth: 40, x: 50, y: 50, imageRadius: 9, imageFilter: 'Sepia'),
        ];
      await t.pumpWidget(MaterialApp(home: Center(child: canvasView(d))));
      expect(t.takeException(), isNull);
    }
  });

  test('doc JSON round trip keeps every field', () {
    final d = Doc(400, 300, bgColor: Colors.blue, bgGradientEnd: Colors.green)
      ..adjust.filter = 'Sepia'
      ..adjust.noise = .3
      ..layers = [
        fancyText()..curve = 40,
        Layer(kind: LayerKind.shape, shape: ShapeKind.bezier),
        Layer(
          kind: LayerKind.drawing,
          strokes: [
            Stroke([const Offset(1, 2), const Offset(3, 4)], Colors.red, 5, erase: true),
          ],
        ),
      ];
    final a = jsonEncode(d.toJson());
    expect(jsonEncode(Doc.fromJson(jsonDecode(a)).toJson()), a);
  });

  test('old project JSON without new fields still loads', () {
    final j = Layer(kind: LayerKind.text).toJson()
      ..remove('curve')
      ..remove('persp')
      ..remove('floorSkew');
    final l = Layer.fromJson(j);
    expect(l.curve, 0);
    expect(l.persp, List.filled(8, 0.0));
    expect(l.floorSkew, .5);
  });

  test('project file export/import restores images', () {
    final id = putImage(Uint8List.fromList([1, 2, 3]));
    final d = Doc(10, 10, bgImageId: id);
    final bytes = exportProjectFile(d);
    imageStore.remove(id);
    final back = importProjectFile(bytes);
    expect(back.bgImageId, id);
    expect(imageStore[id], [1, 2, 3]);
  });

  test('magic erase removes only the connected similar region', () {
    // 4x1: red, red, blue, red
    final px = Uint8List.fromList([255, 0, 0, 255, 250, 0, 0, 255, 0, 0, 255, 255, 255, 0, 0, 255]);
    final out = magicErase(px, 4, 1, 0, 0, 30);
    expect([out[3], out[7], out[11], out[15]], [0, 0, 255, 255]);
  });

  test('brush erase and restore', () {
    final px = Uint8List.fromList(List.filled(5 * 5 * 4, 255));
    final erased = brush(px, px, 5, 5, [2, 2], 1, false);
    expect(erased[(2 * 5 + 2) * 4 + 3], 0);
    expect(erased[3], 255);
    final restored = brush(erased, px, 5, 5, [2, 2], 1, true);
    expect(restored, px);
  });

  test('perspective with zero offsets is identity', () {
    final m = perspectiveMatrix(List.filled(8, 0.0), const Size(200, 100));
    expect(MatrixUtils.transformPoint(m, const Offset(200, 100)).dx, closeTo(200, 1e-6));
    final warped = perspectiveMatrix([0, 0, 0, .2, 0, -.2, 0, 0], const Size(200, 100));
    final p = MatrixUtils.transformPoint(warped, const Offset(200, 0));
    expect(p.dy, closeTo(20, 1e-6)); // top-right corner moved down by 20%
  });

  test('applyStyle copies looks but keeps text and position', () {
    final l = Layer(kind: LayerKind.text, text: 'Mine', x: 5, y: 6);
    applyStyle(l, builtinStyles[4]);
    expect(l.text, 'Mine');
    expect(l.x, 5);
    expect(l.depth, 14);
    applyStyle(l, builtinStyles[0]);
    expect(l.depth, 0); // effects not in the style are reset
  });

  test('filter matrices compose', () {
    expect(mul(identity, filterPresets['Sepia']!), filterPresets['Sepia']);
    expect(adjustMat(Adjust()), everyElement(isA<double>()));
  });

  testWidgets('canvas renders every effect without errors', (t) async {
    final d = Doc(400, 400)
      ..adjust.vignette = .5
      ..adjust.noise = .2
      ..adjust.stripes = .3
      ..borderWidth = 5
      ..layers = [
        fancyText(),
        fancyText()..curve = -60,
        for (final k in ShapeKind.values) Layer(kind: LayerKind.shape, shape: k, x: 100, y: 100, shadowBlur: 4, strokeWidth: 2),
        Layer(
          kind: LayerKind.drawing,
          strokes: [
            Stroke([const Offset(1, 1), const Offset(50, 50)], Colors.red, 4),
          ],
        ),
      ];
    await t.pumpWidget(
      MaterialApp(
        home: Center(
          child: FittedBox(child: canvasView(d, selectedId: d.layers.first.id)),
        ),
      ),
    );
    expect(t.takeException(), isNull);
  });

  // Phone portrait, phone landscape, tablet landscape: no layout may overflow after rotation.
  for (final (screen, dpr) in [(const Size(1080, 2340), 2.75), (const Size(2340, 1080), 2.75), (const Size(2560, 1600), 2.0)]) {
    testWidgets('editor: every tab and panel opens without layout errors at $screen', (t) async {
      t.view.physicalSize = screen;
      t.view.devicePixelRatio = dpr;
      addTearDown(t.view.reset);
      final d = Doc(1080, 1080)
        ..layers = [
          Layer(kind: LayerKind.text, text: 'New Text', font: '', x: 540, y: 540, fontSize: 120),
          Layer(kind: LayerKind.shape, shape: ShapeKind.bezier, x: 300, y: 300),
          Layer(kind: LayerKind.image, imageId: 'missing', x: 700, y: 700),
        ];
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: EditorScreen(d),
        ),
      );
      await t.pump();

      // Panels that only need a tap (others open pickers/dialogs backed by the OS).
      const panelTools = {
        'Size',
        'Color',
        'Gradient',
        'Texture',
        'Style',
        'Align text',
        'Spacing',
        'Line spacing',
        'Curve',
        'Background',
        'Stroke',
        'Shadow',
        'Inner shadow',
        'Emboss',
        '3D text',
        '3D shadow',
        'Reflection',
        'Opacity',
        'Rotate',
        'Position',
        'Align',
        'Perspective',
        '3D rotate',
        'Flip',
        'Shape',
        'Edit points',
        'Filters',
        'Stripes',
        'Border',
        'Fit',
        'Brightness',
        'Contrast',
        'Hue',
        'Saturation',
        'Warmth',
        'Tint',
        'Blur',
        'Vignette',
        'Noise',
      };

      Future<void> tapAll() async {
        final strip = find.byType(ListView).last;
        for (final label in panelTools) {
          final f = find.descendant(of: strip, matching: find.text(label));
          if (f.evaluate().isEmpty) continue;
          await t.ensureVisible(f.first);
          await t.tap(f.first);
          await t.pump();
          expect(t.takeException(), isNull, reason: label);
        }
      }

      for (final layer in d.layers) {
        await t.tap(find.byTooltip('Layers'));
        await t.pumpAndSettle();
        final title = layer.kind == LayerKind.text
            ? 'New Text'
            : layer.kind == LayerKind.shape
            ? 'Shape: bezier'
            : 'Image';
        await t.tap(find.text(title).last);
        await t.pumpAndSettle();
        await tapAll();
      }
      for (final icon in [Icons.style, Icons.wallpaper, Icons.auto_fix_normal]) {
        await t.tap(find.byIcon(icon));
        await t.pump();
        await tapAll();
      }
      // Undo all the way back.
      while (find.byIcon(Icons.undo).evaluate().isNotEmpty &&
          t.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.undo)).onPressed != null) {
        await t.tap(find.byIcon(Icons.undo));
        await t.pump();
      }
      expect(t.takeException(), isNull);
    });
  }
}
