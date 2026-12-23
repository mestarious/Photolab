import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photolab/editor.dart';
import 'package:photolab/models.dart';
import 'package:photolab/presets.dart';
import 'package:photolab/render.dart';
import 'package:photolab/storage.dart';
import 'package:photolab/tools.dart';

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
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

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

  testWidgets('back in full screen preview returns to the editor, not home', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => Navigator.push(ctx, MaterialPageRoute(builder: (_) => EditorScreen(Doc(400, 300)))),
            child: const Text('home'),
          ),
        ),
      ),
    );
    await t.tap(find.text('home'));
    await t.pumpAndSettle();
    await t.tap(find.byType(PopupMenuButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('Full screen preview'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Layers'), findsNothing);

    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byTooltip('Layers'), findsOneWidget);
    expect(find.text('home'), findsNothing);
  });
}
