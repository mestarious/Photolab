import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crop_your_image/crop_your_image.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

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

Future<Uint8List> autoEraseAsync(Uint8List px, int w, int h, double tol) => Isolate.run(() => autoErase(px, w, h, tol));

Future<Uint8List> brushAsync(Uint8List px, Uint8List orig, int w, int h, List<double> pts, double r, bool restore) =>
    Isolate.run(() => brush(px, orig, w, h, pts, r, restore));

Future<Uint8List> rotatePng90(Uint8List bytes) =>
    Isolate.run(() => img.encodePng(img.copyRotate(img.decodeImage(bytes)!, angle: 90), level: 1));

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
    final (Uint8List, int, int) decoded;
    try {
      decoded = await decodeRgba(widget.bytes, 1500);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open this image')));
      Navigator.pop(context);
      return;
    }
    orig = decoded.$1;
    cur = orig;
    w = decoded.$2;
    h = decoded.$3;
    await _show();
  }

  Future<void> _show() async {
    ui.decodeImageFromPixels(cur, w, h, ui.PixelFormat.rgba8888, (im) {
      if (!mounted) return;
      setState(() {
        view?.dispose();
        view = im;
        busy = false;
      });
    });
  }

  Future<void> _apply(Future<Uint8List> Function(Uint8List px) op) async {
    // One edit at a time: a second tap mid-edit would start from stale pixels and its result would be lost.
    if (busy) return;
    setState(() => busy = true);
    undo.add(cur);
    if (undo.length > 15) undo.removeAt(0);
    cur = await op(cur);
    await _show();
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
    final png = await rgbaToPng(px, ww, hh);
    if (mounted) Navigator.pop(context, png);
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
                    cur = undo.removeLast();
                    _show();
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
                    InteractiveViewer(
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
                                foregroundPainter: _TrailPainter(trail, size, mode == EraseMode.restore),
                                child: RawImage(image: view),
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
    child: ChoiceChip(avatar: Icon(i, size: 18), label: Text(label), selected: active, onSelected: busy ? null : (_) => onTap()),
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
  bool busy = false;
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
            onPressed: busy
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
