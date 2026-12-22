import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crop_your_image/crop_your_image.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'models.dart';
import 'presets.dart';
import 'render.dart';

// ---------- Pixel ops (pure, run in a background isolate) ----------

/// Flood-fills from (sx, sy): pixels whose color is within [tol] (0..441) of the seed become transparent.
Uint8List magicErase(Uint8List px, int w, int h, int sx, int sy, double tol) {
  final out = Uint8List.fromList(px);
  final s = (sy * w + sx) * 4;
  if (out[s + 3] == 0) return out;
  final r0 = out[s], g0 = out[s + 1], b0 = out[s + 2];
  final t2 = tol * tol;
  final seen = Uint8List(w * h);
  final stack = <int>[sy * w + sx];
  while (stack.isNotEmpty) {
    final i = stack.removeLast();
    if (seen[i] == 1) continue;
    seen[i] = 1;
    final o = i * 4;
    if (out[o + 3] == 0) continue;
    final dr = out[o] - r0, dg = out[o + 1] - g0, db = out[o + 2] - b0;
    if (dr * dr + dg * dg + db * db > t2) continue;
    out[o + 3] = 0;
    final x = i % w, y = i ~/ w;
    if (x > 0) stack.add(i - 1);
    if (x < w - 1) stack.add(i + 1);
    if (y > 0) stack.add(i - w);
    if (y < h - 1) stack.add(i + w);
  }
  return out;
}

/// Magic erase seeded from all four corners (works for plain/studio backgrounds).
Uint8List autoErase(Uint8List px, int w, int h, double tol) {
  var out = px;
  for (final (x, y) in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]) {
    out = magicErase(out, w, h, x, y, tol);
  }
  return out;
}

/// Erases (or restores from [orig]) circles of [radius] along [pts] (flattened x,y pairs).
Uint8List brush(Uint8List px, Uint8List orig, int w, int h, List<double> pts, double radius, bool restore) {
  final out = Uint8List.fromList(px);
  final r = radius.ceil(), r2 = radius * radius;
  void dab(double cx, double cy) {
    for (var y = (cy - r).floor(); y <= cy + r; y++) {
      if (y < 0 || y >= h) continue;
      for (var x = (cx - r).floor(); x <= cx + r; x++) {
        if (x < 0 || x >= w) continue;
        if ((x - cx) * (x - cx) + (y - cy) * (y - cy) > r2) continue;
        final o = (y * w + x) * 4;
        if (restore) {
          out.setRange(o, o + 4, orig, o);
        } else {
          out[o + 3] = 0;
        }
      }
    }
  }

  for (var i = 0; i + 1 < pts.length; i += 2) {
    dab(pts[i], pts[i + 1]);
    // Fill gaps between fast-moving touch samples.
    if (i + 3 < pts.length) {
      final dx = pts[i + 2] - pts[i], dy = pts[i + 3] - pts[i + 1];
      final n = ((dx.abs() + dy.abs()) / (radius / 2 + 1)).ceil();
      for (var k = 1; k < n; k++) {
        dab(pts[i] + dx * k / n, pts[i + 1] + dy * k / n);
      }
    }
  }
  return out;
}

/// decodeImageFromPixels wants premultiplied alpha: without this, erased pixels keep showing their old color.
Uint8List premultiply(Uint8List px) {
  final out = Uint8List.fromList(px);
  for (var i = 0; i < out.length; i += 4) {
    final a = out[i + 3];
    if (a == 255) continue;
    for (var k = i; k < i + 3; k++) {
      out[k] = out[k] * a ~/ 255;
    }
  }
  return out;
}

// ---------- Background-isolate wrappers ----------
// Top-level on purpose: a closure created inside a State method can drag the State
// (and its BuildContext) into the isolate message, which throws "object is unsendable".

Future<(Uint8List, int, int)> decodeRgba(Uint8List bytes, int maxSide) => Isolate.run(() {
  var im = img.decodeImage(bytes)!;
  if (im.width > maxSide || im.height > maxSide) {
    im = im.width > im.height ? img.copyResize(im, width: maxSide) : img.copyResize(im, height: maxSide);
  }
  im = im.convert(numChannels: 4);
  // Own copy: getBytes may return a view, and later code uses .buffer directly.
  return (Uint8List.fromList(im.getBytes(order: img.ChannelOrder.rgba)), im.width, im.height);
});

Future<Uint8List> rgbaToPng(Uint8List px, int w, int h) => Isolate.run(
  () => img.encodePng(img.Image.fromBytes(width: w, height: h, bytes: px.buffer, numChannels: 4, order: img.ChannelOrder.rgba)),
);

Future<Uint8List> magicEraseAsync(Uint8List px, int w, int h, int x, int y, double tol) =>
    Isolate.run(() => magicErase(px, w, h, x, y, tol));

Future<Uint8List> premultiplyAsync(Uint8List px) => Isolate.run(() => premultiply(px));

Future<Uint8List> autoEraseAsync(Uint8List px, int w, int h, double tol) => Isolate.run(() => autoErase(px, w, h, tol));

Future<Uint8List> brushAsync(Uint8List px, Uint8List orig, int w, int h, List<double> pts, double r, bool restore) =>
    Isolate.run(() => brush(px, orig, w, h, pts, r, restore));

Future<Uint8List> rotatePng90(Uint8List bytes) =>
    Isolate.run(() => img.encodePng(img.copyRotate(img.decodeImage(bytes)!, angle: 90), level: 1));

// ---------- Size / aspect ratio dialog ----------

/// Asks for a canvas size, in pixels or as an aspect ratio. With [ratioOnly] the result is the bare w:h ratio.
Future<Size?> askSize(BuildContext context, {Size initial = const Size(1080, 1080), bool ratioOnly = false}) =>
    showDialog<Size>(context: context, builder: (_) => _SizeDialog(initial, ratioOnly));

class _SizeDialog extends StatefulWidget {
  final Size initial;
  final bool ratioOnly;
  const _SizeDialog(this.initial, this.ratioOnly);

  @override
  State<_SizeDialog> createState() => _SizeDialogState();
}

class _SizeDialogState extends State<_SizeDialog> {
  late bool ratio = widget.ratioOnly;
  late final wc = TextEditingController(text: ratio ? '5' : '${widget.initial.width.round()}');
  late final hc = TextEditingController(text: ratio ? '7' : '${widget.initial.height.round()}');

  @override
  void dispose() {
    wc.dispose();
    hc.dispose();
    super.dispose();
  }

  /// The size typed so far, or null when it can't be used.
  Size? get value {
    final w = double.tryParse(wc.text.trim().replaceAll(',', '.')), h = double.tryParse(hc.text.trim().replaceAll(',', '.'));
    if (w == null || h == null || !w.isFinite || !h.isFinite || w <= 0 || h <= 0) return null;
    final px = ratio ? sizeForRatio(w, h) : Size(w.roundToDouble(), h.roundToDouble());
    if (!validCanvas(px.width, px.height)) return null;
    return widget.ratioOnly ? Size(w, h) : px;
  }

  void _set(String w, String h) => setState(() {
    wc.text = w;
    hc.text = h;
  });

  Widget _field(TextEditingController c, String label) => Expanded(
    child: TextField(
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label),
      onChanged: (_) => setState(() {}),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final v = value;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.ratioOnly ? 'Custom aspect ratio' : 'Image size'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.ratioOnly) ...[
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('Pixels')),
                ButtonSegment(value: true, label: Text('Ratio')),
              ],
              selected: {ratio},
              onSelectionChanged: (s) {
                final px = value ?? widget.initial;
                ratio = s.first;
                ratio ? _set('5', '7') : _set('${px.width.round()}', '${px.height.round()}');
              },
            ),
            const SizedBox(height: 12),
          ],
          if (!ratio)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in canvasPresets.entries)
                  ActionChip(
                    label: Text(e.key),
                    onPressed: () => _set('${e.value.width.round()}', '${e.value.height.round()}'),
                  ),
              ],
            ),
          Row(
            children: [
              _field(wc, 'Width'),
              IconButton(
                tooltip: 'Swap width and height',
                icon: const Icon(Icons.swap_horiz),
                onPressed: () => _set(hc.text, wc.text),
              ),
              _field(hc, 'Height'),
            ],
          ),
          const SizedBox(height: 8),
          if (v == null)
            Text(
              ratio ? 'Enter two numbers, for example 5 and 7' : 'Enter sizes from 16 to ${maxCanvasSide.round()}',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            )
          else if (ratio && !widget.ratioOnly)
            Text('${v.width.round()} × ${v.height.round()} px'),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: v == null ? null : () => Navigator.pop(context, v), child: const Text('Apply')),
      ],
    );
  }
}

// ---------- Background eraser screen ----------

enum EraseMode { magic, erase, restore, move }

class EraserScreen extends StatefulWidget {
  final Uint8List bytes;
  const EraserScreen(this.bytes, {super.key});

  @override
  State<EraserScreen> createState() => _EraserScreenState();
}

class _EraserScreenState extends State<EraserScreen> {
  late Uint8List orig, cur;
  int w = 0, h = 0;
  ui.Image? view;
  final undo = <Uint8List>[];
  EraseMode mode = EraseMode.magic;
  double tol = 60, size = 30;
  bool busy = true;
  final trail = <Offset>[];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final decoded = await decodeRgba(widget.bytes, 1500);
      orig = decoded.$1;
      cur = orig;
      w = decoded.$2;
      h = decoded.$3;
      await _show();
    } catch (e) {
      _failed(e);
    }
  }

  void _failed(Object e) {
    if (!mounted) return;
    setState(() => busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not edit this image: $e')));
  }

  @override
  void dispose() {
    view?.dispose();
    super.dispose();
  }

  Future<void> _show() async {
    ui.decodeImageFromPixels(await premultiplyAsync(cur), w, h, ui.PixelFormat.rgba8888, (im) {
      if (!mounted) return im.dispose();
      setState(() {
        view?.dispose();
        view = im;
        busy = false;
      });
    });
  }

  Future<void> _apply(Future<Uint8List> Function(Uint8List px) op) async {
    setState(() => busy = true);
    try {
      final next = await op(cur);
      undo.add(cur);
      if (undo.length > 15) undo.removeAt(0);
      cur = next;
      await _show();
    } catch (e) {
      _failed(e);
    }
  }

  void _tap(Offset p) {
    if (mode != EraseMode.magic) return;
    final x = p.dx.round().clamp(0, w - 1), y = p.dy.round().clamp(0, h - 1);
    final ww = w, hh = h, t = tol;
    _apply((px) => magicEraseAsync(px, ww, hh, x, y, t));
  }

  void _strokeEnd() {
    if (trail.isEmpty) return;
    final pts = [
      for (final o in trail) ...[o.dx, o.dy],
    ];
    trail.clear();
    final ww = w, hh = h, r = size, restore = mode == EraseMode.restore, o = orig;
    _apply((px) => brushAsync(px, o, ww, hh, pts, r, restore));
  }

  Future<void> _done() async {
    setState(() => busy = true);
    final px = cur, ww = w, hh = h;
    try {
      final png = await rgbaToPng(px, ww, hh);
      if (mounted) Navigator.pop(context, png);
    } catch (e) {
      _failed(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final drawing = mode == EraseMode.erase || mode == EraseMode.restore;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Remove Background'),
        actions: [
          IconButton(
            icon: const Icon(Icons.undo),
            onPressed: undo.isEmpty || busy
                ? null
                : () {
                    setState(() => busy = true);
                    cur = undo.removeLast();
                    _show().catchError(_failed);
                  },
          ),
          IconButton(icon: const Icon(Icons.check), onPressed: busy || view == null ? null : _done),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  if (view != null)
                    // A second stroke started before the first finished would overwrite it.
                    AbsorbPointer(
                      absorbing: busy,
                      child: InteractiveViewer(
                        maxScale: 8,
                        panEnabled: mode == EraseMode.move,
                        scaleEnabled: mode == EraseMode.move,
                        child: Center(
                          child: FittedBox(
                            child: GestureDetector(
                              onTapUp: (d) => _tap(d.localPosition),
                              onPanStart: drawing ? (d) => setState(() => trail.add(d.localPosition)) : null,
                              onPanUpdate: drawing ? (d) => setState(() => trail.add(d.localPosition)) : null,
                              onPanEnd: drawing ? (_) => _strokeEnd() : null,
                              child: SizedBox(
                                width: w.toDouble(),
                                height: h.toDouble(),
                                child: CustomPaint(
                                  painter: Checkerboard(),
                                  foregroundPainter: _TrailPainter(trail, size, mode == EraseMode.restore),
                                  child: RawImage(image: view),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (busy) const Center(child: CircularProgressIndicator()),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Text(mode == EraseMode.magic ? 'Tolerance' : 'Brush size'),
                  Expanded(
                    child: mode == EraseMode.magic
                        ? Slider(value: tol, min: 5, max: 200, onChanged: (v) => setState(() => tol = v))
                        : Slider(value: size, min: 3, max: 150, onChanged: (v) => setState(() => size = v)),
                  ),
                ],
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
              child: Row(
                children: [
                  _btn(Icons.auto_awesome, 'Auto', () {
                    final ww = w, hh = h, t = tol;
                    _apply((px) => autoEraseAsync(px, ww, hh, t));
                  }),
                  _mode(Icons.auto_fix_high, 'Magic', EraseMode.magic),
                  _mode(Icons.cleaning_services, 'Erase', EraseMode.erase),
                  _mode(Icons.brush, 'Restore', EraseMode.restore),
                  _mode(Icons.zoom_in, 'Zoom', EraseMode.move),
                  _btn(Icons.restart_alt, 'Reset', () => _apply((_) async => orig)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mode(IconData i, String label, EraseMode m) => _btn(i, label, () => setState(() => mode = m), active: mode == m);

  Widget _btn(IconData i, String label, VoidCallback onTap, {bool active = false}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: ChoiceChip(
      avatar: Icon(i, size: 18),
      label: Text(label),
      selected: active,
      onSelected: busy ? null : (_) => onTap(),
    ),
  );
}

class _TrailPainter extends CustomPainter {
  final List<Offset> pts;
  final double size;
  final bool restore;
  _TrailPainter(this.pts, this.size, this.restore);

  @override
  void paint(Canvas c, Size s) {
    final p = Paint()..color = (restore ? Colors.green : Colors.red).withValues(alpha: .45);
    for (final o in pts) {
      c.drawCircle(o, size, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

// ---------- Crop screen ----------

class CropScreen extends StatefulWidget {
  final Uint8List bytes;
  const CropScreen(this.bytes, {super.key});

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  final ctrl = CropController();
  bool busy = false, ready = false;
  static const ratios = {
    'Free': null,
    '1:1': 1.0,
    '4:5': .8,
    '3:4': .75,
    '9:16': 9 / 16,
    '16:9': 16 / 9,
    '4:3': 4 / 3,
    '2:3': 2 / 3,
  };
  String ratio = 'Free';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Crop'),
        actions: [
          IconButton(
            icon: const Icon(Icons.check),
            onPressed: busy || !ready
                ? null
                : () {
                    setState(() => busy = true);
                    ctrl.crop();
                  },
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Crop(
                image: widget.bytes,
                controller: ctrl,
                baseColor: Colors.black,
                onStatusChanged: (s) {
                  if (s == CropStatus.ready && !ready) setState(() => ready = true);
                },
                onCropped: (r) {
                  if (!mounted) return;
                  switch (r) {
                    case CropSuccess(:final croppedImage):
                      Navigator.pop(context, croppedImage);
                    case CropFailure():
                      setState(() => busy = false);
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Crop failed')));
                  }
                },
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  for (final e in ratios.entries)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        label: Text(e.key),
                        selected: ratio == e.key,
                        onSelected: (_) => setState(() {
                          ratio = e.key;
                          ctrl.aspectRatio = e.value;
                        }),
                      ),
                    ),
                  ChoiceChip(
                    label: Text(ratios.containsKey(ratio) ? 'Custom…' : ratio),
                    selected: !ratios.containsKey(ratio),
                    onSelected: (_) async {
                      final r = await askSize(context, ratioOnly: true);
                      if (r == null || !mounted) return;
                      String n(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';
                      setState(() {
                        ratio = 'Custom ${n(r.width)}:${n(r.height)}';
                        ctrl.aspectRatio = r.width / r.height;
                      });
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
