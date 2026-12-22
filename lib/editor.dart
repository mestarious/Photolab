import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/rendering.dart' hide Layer;
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:gal/gal.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'models.dart';
import 'presets.dart';
import 'render.dart';
import 'storage.dart';
import 'tools.dart';

enum Tab { styles, text, elements, background, effects }

class EditorScreen extends StatefulWidget {
  final Doc doc;
  final String? projectId;
  const EditorScreen(this.doc, {super.key, this.projectId});

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  late Doc doc = widget.doc;
  late String? projectId = widget.projectId;
  final boundary = GlobalKey();
  final past = <String>[], future = <String>[];
  String? selId;
  String? panel;
  Tab tab = Tab.text;
  bool drawing = false, eraser = false, zoom = false, grid = false, fullscreen = false, editPoints = false;
  Color brushColor = Colors.white;
  double brushSize = 12;
  int perspCorner = 0;
  int bezierPoint = 0;
  Timer? _autosaveTimer;
  List<Map<String, dynamic>> userStyles = [];

  // gesture start state
  final canvasKey = GlobalKey();
  int _pointers = 0;
  bool dirty = false, busy = false;
  Offset _h0 = Offset.zero;
  Offset _f0 = Offset.zero;
  double _x0 = 0, _y0 = 0, _s0 = 1, _r0 = 0;

  Layer? get sel => doc.layers.where((l) => l.id == selId).firstOrNull;

  @override
  void initState() {
    super.initState();
    past.add(jsonEncode(doc.toJson()));
    loadUserStyles().then((s) {
      if (mounted) setState(() => userStyles = s);
    });
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
    _lifecycle = AppLifecycleListener(onHide: _flushAutosave);
  }

  late final AppLifecycleListener _lifecycle;

  /// A downloaded font arrives after the text was laid out with the fallback font.
  void _fontsChanged() => setState(() {});

  @override
  void dispose() {
    _lifecycle.dispose();
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    _flushAutosave();
    super.dispose();
  }

  // ---------- History ----------

  void commit() {
    final s = jsonEncode(doc.toJson());
    if (past.isNotEmpty && past.last == s) return setState(() {});
    past.add(s);
    if (past.length > 80) past.removeAt(0);
    future.clear();
    _changed();
    setState(() {});
    // The resize handle is placed from the layer's laid-out size, known only after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  void _changed() {
    dirty = true;
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(const Duration(seconds: 2), () => autosave(doc));
  }

  /// Writes a pending autosave now: a hidden app can be killed without notice.
  /// Does nothing without changes, so just opening a project keeps the previous autosave.
  void _flushAutosave() {
    if (!(_autosaveTimer?.isActive ?? false)) return;
    _autosaveTimer!.cancel();
    autosave(doc);
  }

  void _load(String s) {
    doc = Doc.fromJson(jsonDecode(s));
    if (sel == null) _deselect();
    _changed();
    setState(() {});
  }

  /// Runs one slow job at a time and tells the user when it fails. True when it finished.
  Future<bool> run(String failed, Future<void> Function() job) async {
    if (busy || !mounted) return false;
    setState(() => busy = true);
    try {
      await job();
      return true;
    } catch (e) {
      toast('$failed: $e');
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void undo() {
    if (past.length < 2) return;
    future.add(past.removeLast());
    _load(past.last);
  }

  void redo() {
    if (future.isEmpty) return;
    past.add(future.removeLast());
    _load(past.last);
  }

  // ---------- Layers ----------

  void addLayer(Layer l) {
    doc.layers.add(l);
    selId = l.id;
    commit();
  }

  Layer newText(String text) =>
      Layer(kind: LayerKind.text, name: 'Text', text: text, x: doc.width / 2, y: doc.height / 2, fontSize: doc.width / 9);

  void deleteSel() {
    doc.layers.removeWhere((l) => l.id == selId);
    _deselect();
    commit();
  }

  void _deselect() {
    selId = null;
    panel = null;
    editPoints = false;
    drawing = false;
  }

  void duplicateSel() {
    final l = sel;
    if (l == null) return;
    addLayer(
      l.copy()
        ..x += doc.width * .04
        ..y += doc.width * .04,
    );
  }

  void moveSel(int dir) {
    final l = sel;
    if (l == null) return;
    final i = doc.layers.indexOf(l);
    doc.layers.removeAt(i);
    doc.layers.insert(dir > 0 ? doc.layers.length : 0, l);
    commit();
  }

  void select(Layer l) {
    if (drawing) return;
    setState(() {
      selId = l.id;
      editPoints = false;
      panel = null;
      tab = l.kind == LayerKind.text ? Tab.text : Tab.elements;
    });
  }

  /// On-canvas size of a layer (unrotated), measured from the last frame.
  Size layerSize(Layer l) {
    final ctx = layerKeys[l.id]?.currentContext;
    final s = ctx != null && ctx.mounted ? (ctx.findRenderObject() as RenderBox?)?.size ?? Size.zero : Size.zero;
    return s * l.scale;
  }

  // ---------- Pickers ----------

  Future<(Uint8List, Size)?> pickImage(ImageSource src, {int maxSide = 2048}) async {
    (Uint8List, Size)? r;
    await run('Could not open image', () async {
      final f = await ImagePicker().pickImage(source: src);
      if (f != null) r = await loadScaled(await f.readAsBytes(), maxSide: maxSide);
    });
    return mounted ? r : null;
  }

  void toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 2)));
  }

  Future<void> setBackgroundPhoto(ImageSource src) async {
    final b = await pickImage(src);
    if (b == null) return;
    // The canvas keeps the size the user chose; "Match photo" adopts the photo's own.
    doc.bgImageId = putImage(b.$1);
    doc.bgFlipX = doc.bgFlipY = false;
    commit();
  }

  Future<void> matchPhoto() async {
    final b = imageStore[doc.bgImageId];
    if (b == null) return toast('Add a background photo first');
    await run('Could not read photo', () async {
      final s = await imageSize(b);
      resizeCanvas(s.width, s.height);
      commit();
    });
  }

  /// Changes canvas size, keeping layers at the same relative positions.
  void resizeCanvas(double w, double h) {
    final fx = w / doc.width, fy = h / doc.height;
    for (final l in doc.layers) {
      l.x *= fx;
      l.y *= fy;
      for (final s in l.strokes) {
        s.points = [for (final p in s.points) Offset(p.dx * fx, p.dy * fy)];
      }
    }
    doc.width = w;
    doc.height = h;
  }

  Future<void> addImageLayer(ImageSource src) async {
    final b = await pickImage(src, maxSide: 1600);
    if (b == null) return;
    final (bytes, size) = b;
    addLayer(
      Layer(
        kind: LayerKind.image,
        name: 'Image',
        imageId: putImage(bytes),
        x: doc.width / 2,
        y: doc.height / 2,
        imageWidth: math.min(size.width, doc.width * .6),
      ),
    );
  }

  Future<void> editText(Layer l) async {
    final c = TextEditingController(text: l.text);
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit text'),
        content: TextField(controller: c, autofocus: true, maxLines: null, minLines: 2),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
    if (r != null && r.trim().isNotEmpty) {
      l.text = r;
      commit();
    }
  }

  Future<void> addTextDialog() async {
    final l = newText('');
    final c = TextEditingController();
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add text'),
        content: TextField(controller: c, autofocus: true, maxLines: null, minLines: 2),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Add')),
        ],
      ),
    );
    if (r == null || r.trim().isEmpty) return;
    l.text = r;
    tab = Tab.text;
    addLayer(l);
  }

  Future<void> addQuote() async {
    final q = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => ListView(
        children: [
          const ListTile(
            title: Text('Quotes', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          for (final q in quotes) ListTile(title: Text(q), onTap: () => Navigator.pop(ctx, q)),
        ],
      ),
    );
    if (q == null) return;
    tab = Tab.text;
    addLayer(newText(q)..fontSize = doc.width / 16);
  }

  Future<void> addSticker() async {
    final e = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * .6,
        child: GridView.count(
          crossAxisCount: 7,
          children: [
            for (final s in stickers)
              InkWell(
                onTap: () => Navigator.pop(ctx, s),
                child: Center(child: Text(s, style: const TextStyle(fontSize: 30))),
              ),
          ],
        ),
      ),
    );
    if (e == null) return;
    addLayer(
      newText(e)
        ..name = 'Sticker'
        ..font = ''
        ..fontSize = doc.width / 4,
    );
  }

  Future<void> addShape(ShapeKind k) async {
    final s = doc.width * .35;
    addLayer(
      Layer(
        kind: LayerKind.shape,
        name: 'Shape',
        shape: k,
        x: doc.width / 2,
        y: doc.height / 2,
        width: k == ShapeKind.line || k == ShapeKind.arrow ? s * 1.4 : s,
        height: k == ShapeKind.line ? s * .2 : s * (k == ShapeKind.arrow ? .6 : 1),
        color: const Color(0xFFFFC107),
        fill: k != ShapeKind.bezier,
        strokeWidth: k == ShapeKind.bezier || k == ShapeKind.line ? doc.width / 80 : 0,
      ),
    );
    if (k == ShapeKind.bezier) setState(() => editPoints = true);
  }

  Future<void> pickShape() async {
    final k = await showModalBottomSheet<ShapeKind>(
      context: context,
      builder: (ctx) => SafeArea(
        child: GridView.count(
          crossAxisCount: 4,
          padding: const EdgeInsets.all(12),
          shrinkWrap: true,
          children: [
            for (final k in ShapeKind.values)
              InkWell(
                onTap: () => Navigator.pop(ctx, k),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: CustomPaint(
                    painter: ShapePainter(
                      Layer(
                        kind: LayerKind.shape,
                        shape: k,
                        color: Colors.white70,
                        fill: !isOpenShape(k),
                        strokeWidth: isOpenShape(k) ? 3 : 0,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (k != null) addShape(k);
  }

  Future<void> pickFont(Layer l) async {
    final f = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * .7,
        child: ListView(
          children: [
            ListTile(
              leading: const Icon(Icons.upload_file),
              title: const Text('Import font (.ttf / .otf)'),
              onTap: () async {
                final pf = await FilePicker.pickFile();
                if (pf == null) return;
                try {
                  final fam = await importFont(pf.name, await pf.readAsBytes());
                  if (ctx.mounted) Navigator.pop(ctx, fam);
                } catch (e) {
                  toast('Font import failed: $e');
                }
              },
            ),
            for (final name in [...customFonts, ...googleFontNames])
              ListTile(
                selected: name == l.font,
                title: Text(name, style: fontStyle(name, const TextStyle(fontSize: 22))),
                onTap: () => Navigator.pop(ctx, name),
              ),
          ],
        ),
      ),
    );
    if (f != null) {
      l.font = f;
      commit();
    }
  }

  // ---------- Background image ops ----------

  Future<void> cropBackground() async {
    final b = imageStore[doc.bgImageId];
    if (b == null) return toast('Add a background photo first');
    final out = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => CropScreen(b)));
    if (out == null) return;
    await run('Crop failed', () async {
      final (bytes, size) = await loadScaled(out);
      resizeCanvas(size.width, size.height);
      doc.bgImageId = putImage(bytes);
      commit();
    });
  }

  Future<void> rotateBackground() => run('Rotate failed', () async {
    final b = imageStore[doc.bgImageId];
    if (b != null) {
      final out = await rotatePng90(b);
      doc.bgImageId = putImage(out);
    }
    // Flips are applied after the photo's own rotation, so a mirrored axis turns with it.
    final flipX = doc.bgFlipX;
    doc
      ..bgFlipX = doc.bgFlipY
      ..bgFlipY = flipX;
    // 90° clockwise: (x, y) in w×h maps to (h - y, x) in h×w.
    final w = doc.width, h = doc.height;
    for (final l in doc.layers) {
      final nx = h - l.y, ny = l.x;
      l
        ..x = nx
        ..y = ny;
      for (final st in l.strokes) {
        st.points = [for (final p in st.points) Offset(h - p.dy, p.dx)];
      }
    }
    doc.width = h;
    doc.height = w;
    commit();
  });

  Future<void> eraseBackground(String? imageId, void Function(String) set) async {
    final b = imageStore[imageId];
    if (b == null) return toast('No image to edit');
    final out = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => EraserScreen(b)));
    if (out == null) return;
    set(putImage(out));
    commit();
  }

  Future<void> cropImageLayer(Layer l) async {
    final b = imageStore[l.imageId];
    if (b == null) return;
    final out = await Navigator.push<Uint8List>(context, MaterialPageRoute(builder: (_) => CropScreen(b)));
    if (out == null) return;
    await run('Crop failed', () async {
      // Keep the picture at the same scale instead of blowing the crop up to the old width.
      l.imageWidth *= (await imageSize(out)).width / (await imageSize(b)).width;
      l.imageId = putImage(out);
      commit();
    });
  }

  Future<void> replaceImage(Layer l) async {
    final b = await pickImage(ImageSource.gallery, maxSide: 1600);
    if (b == null) return;
    l.imageId = putImage(b.$1);
    commit();
  }

  Future<void> canvasSizeDialog() async {
    final r = await askSize(context, initial: Size(doc.width, doc.height));
    if (r == null) return;
    resizeCanvas(r.width, r.height);
    commit();
  }

  // ---------- Export / save ----------

  Future<Uint8List> capture({double pixelRatio = 1}) async {
    try {
      await GoogleFonts.pendingFonts().timeout(const Duration(seconds: 5));
    } catch (_) {
      // Offline: export with the fallback font that is on screen.
    }
    if (!mounted) throw StateError('Editor closed');
    final prevSel = selId, prevGrid = grid, prevPoints = editPoints;
    setState(() {
      selId = null;
      grid = false;
      editPoints = false;
    });
    await WidgetsBinding.instance.endOfFrame;
    try {
      final ro = boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final im = await ro.toImage(pixelRatio: pixelRatio);
      final data = await im.toByteData(format: ui.ImageByteFormat.png);
      im.dispose();
      return data!.buffer.asUint8List();
    } finally {
      if (mounted) {
        setState(() {
          selId = prevSel;
          grid = prevGrid;
          editPoints = prevPoints;
        });
      }
    }
  }

  Future<bool> saveProj() => run('Could not save', () async {
    Uint8List? thumb;
    try {
      thumb = await capture(pixelRatio: 360 / math.max(doc.width, doc.height));
    } catch (e) {
      debugPrint('No thumbnail: $e'); // never lose the project over its preview
    }
    dirty = false;
    try {
      projectId = await saveProject(doc, thumb, id: projectId);
    } catch (_) {
      dirty = true;
      rethrow;
    }
    toast('Project saved');
  });

  /// iPads refuse to share without a place to anchor the popover.
  Rect get _shareOrigin => Rect.fromCenter(center: MediaQuery.sizeOf(context).center(Offset.zero), width: 1, height: 1);

  Future<void> exportDialog({bool share = false}) async {
    var jpg = false;
    var quality = 92.0;
    var scale = 1.0;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          scrollable: true,
          title: Text(share ? 'Share image' : 'Export image'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('PNG')),
                  ButtonSegment(value: true, label: Text('JPG')),
                ],
                selected: {jpg},
                onSelectionChanged: (s) => set(() => jpg = s.first),
              ),
              if (jpg)
                Row(
                  children: [
                    const Text('Quality'),
                    Expanded(
                      child: Slider(value: quality, min: 30, max: 100, onChanged: (v) => set(() => quality = v)),
                    ),
                    Text('${quality.round()}'),
                  ],
                ),
              const SizedBox(height: 8),
              Text('Size: ${(doc.width * scale).round()} × ${(doc.height * scale).round()}'),
              Wrap(
                spacing: 6,
                children: [
                  // Larger than 8192 px is beyond what many phone GPUs can draw.
                  for (final s in [.5, 1.0, 1.5, 2.0, 3.0].where((s) => s * math.max(doc.width, doc.height) <= 8192))
                    ChoiceChip(label: Text('${s}x'), selected: scale == s, onSelected: (_) => set(() => scale = s)),
                ],
              ),
              if (!jpg)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('PNG keeps transparency.', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(share ? 'Share' : 'Save to gallery')),
          ],
        ),
      ),
    );
    if (go != true) return;
    final ext = jpg ? 'jpg' : 'png';
    await run('Export failed', () async {
      var bytes = await capture(pixelRatio: scale);
      if (jpg) bytes = await pngToJpgAsync(bytes, quality.round());
      if (share) {
        final f = await writeTemp(bytes, ext);
        await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], sharePositionOrigin: _shareOrigin));
      } else {
        if (!await Gal.hasPermission()) await Gal.requestPermission();
        await Gal.putImageBytes(bytes, name: 'photolab_${DateTime.now().millisecondsSinceEpoch}');
        toast('Saved to gallery');
      }
    });
  }

  Future<void> exportProject() => run('Export failed', () async {
    final f = await writeTemp(exportProjectFile(doc), 'plab');
    await SharePlus.instance.share(
      ShareParams(files: [XFile(f.path)], text: 'Photo Editor 360 project', sharePositionOrigin: _shareOrigin),
    );
  });

  void _replaceDoc(Doc d) {
    doc = d;
    _deselect();
    projectId = null; // saving must not overwrite the project that was open before
    commit();
  }

  Future<void> openProjectFile() => run('Could not open', () async {
    final pf = await FilePicker.pickFile();
    if (pf != null) _replaceDoc(importProjectFile(await pf.readAsBytes()));
  });

  Future<void> recover() => run('Could not recover', () async {
    final d = await recoverAutosave();
    d == null ? toast('No autosave found') : _replaceDoc(d);
  });

  Future<void> menu(String v) async {
    switch (v) {
      case 'gallery':
        await setBackgroundPhoto(ImageSource.gallery);
      case 'camera':
        await setBackgroundPhoto(ImageSource.camera);
      case 'fullscreen':
        setState(() => fullscreen = true);
      case 'export':
        await exportDialog();
      case 'size':
        await canvasSizeDialog();
      case 'recover':
        await recover();
      case 'open':
        await openProjectFile();
      case 'exportProject':
        await exportProject();
      case 'about':
        showAboutDialog(
          context: context,
          applicationName: 'Photo Editor 360',
          applicationVersion: '1.0',
          children: const [Text('Photo & text editor.')],
        );
      case 'exit':
        if (await _confirmLeave() && mounted) {
          dirty = false;
          Navigator.pop(context);
        }
    }
  }

  // ---------- Canvas gestures ----------

  void _scaleStart(ScaleStartDetails d) {
    _f0 = d.localFocalPoint;
    if (drawing) {
      final dl = sel;
      if (dl == null || dl.kind != LayerKind.drawing) return;
      dl.strokes.add(Stroke([d.localFocalPoint], brushColor, brushSize, erase: eraser));
      setState(() {});
      return;
    }
    final l = sel;
    if (l == null) return;
    _x0 = l.x;
    _y0 = l.y;
    _s0 = l.scale;
    _r0 = l.rotation;
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    final l = sel;
    if (l == null) return;
    if (drawing) {
      if (l.kind == LayerKind.drawing && l.strokes.isNotEmpty) {
        setState(() => l.strokes.last.points.add(d.localFocalPoint));
      }
      return;
    }
    if (l.locked || l.kind == LayerKind.drawing || editPoints) return;
    setState(() {
      l.x = _x0 + d.localFocalPoint.dx - _f0.dx;
      l.y = _y0 + d.localFocalPoint.dy - _f0.dy;
      if (d.pointerCount > 1) {
        l.scale = (_s0 * d.scale).clamp(.05, 20);
        l.rotation = _r0 + d.rotation;
      }
    });
  }

  void _pointDrag(Layer l, Offset local, Size size, bool start) {
    final u = (local.dx / size.width).clamp(0.0, 1.0), v = (local.dy / size.height).clamp(0.0, 1.0);
    if (start) {
      var best = double.infinity;
      for (var i = 0; i < 4; i++) {
        final dd = (Offset(l.bezier[i * 2], l.bezier[i * 2 + 1]) - Offset(u, v)).distance;
        if (dd < best) {
          best = dd;
          bezierPoint = i;
        }
      }
    }
    setState(() {
      l.bezier[bezierPoint * 2] = u;
      l.bezier[bezierPoint * 2 + 1] = v;
    });
  }

  /// One-finger resize/rotate handle at the selected layer's corner.
  Offset? handlePos(Layer l) {
    if (l.kind == LayerKind.drawing || l.locked || drawing || editPoints) return null;
    final ctx = layerKeys[l.id]?.currentContext;
    final ro = ctx != null && ctx.mounted ? ctx.findRenderObject() as RenderBox? : null;
    if (ro == null || !ro.hasSize) return null;
    final half = Offset(ro.size.width / 2 * l.scale, ro.size.height / 2 * l.scale);
    final c = math.cos(l.rotation), s = math.sin(l.rotation);
    // Kept on the canvas: outside it the handle can't receive touches.
    return Offset(
      (l.x + half.dx * c - half.dy * s).clamp(0, doc.width),
      (l.y + half.dx * s + half.dy * c).clamp(0, doc.height),
    );
  }

  Offset _toCanvas(Offset global) => (canvasKey.currentContext!.findRenderObject() as RenderBox).globalToLocal(global);

  void _handleStart(Layer l, DragStartDetails d) {
    _h0 = _toCanvas(d.globalPosition) - Offset(l.x, l.y);
    _s0 = l.scale;
    _r0 = l.rotation;
  }

  void _handleUpdate(Layer l, DragUpdateDetails d) {
    final v = _toCanvas(d.globalPosition) - Offset(l.x, l.y);
    if (_h0.distance < 1) return;
    setState(() {
      l.scale = (_s0 * v.distance / _h0.distance).clamp(.05, 20);
      l.rotation = _r0 + v.direction - _h0.direction;
    });
  }

  void startDrawing() {
    var dl = sel?.kind == LayerKind.drawing ? sel : null;
    if (dl == null) {
      dl = Layer(kind: LayerKind.drawing, name: 'Drawing');
      doc.layers.add(dl);
    }
    brushSize = doc.width / 80;
    setState(() {
      selId = dl!.id;
      drawing = true;
      zoom = false;
      panel = 'draw';
    });
  }

  void stopDrawing() {
    if (!drawing) return;
    drawing = false;
    panel = null;
    if (sel?.strokes.isEmpty ?? false) return deleteSel();
    commit();
  }

  // ---------- UI helpers ----------

  Widget sl(String label, double v, double min, double max, void Function(double) set, {int dec = 0, String suffix = ''}) {
    return Row(
      children: [
        SizedBox(width: 92, child: Text(label, style: const TextStyle(fontSize: 13))),
        Expanded(
          child: Slider(
            value: v.clamp(min, max).toDouble(),
            min: min,
            max: max,
            onChanged: (x) => setState(() => set(x)),
            onChangeEnd: (_) => commit(),
          ),
        ),
        SizedBox(width: 48, child: Text('${v.toStringAsFixed(dec)}$suffix', style: const TextStyle(fontSize: 12))),
      ],
    );
  }

  Future<Color?> pickColor(Color start) {
    var c = start;
    return showDialog<Color>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: SingleChildScrollView(
          child: ColorPicker(pickerColor: start, onColorChanged: (v) => c = v, enableAlpha: true, hexInputBar: true),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c), child: const Text('OK')),
        ],
      ),
    );
  }

  Widget colors(Color? cur, void Function(Color?) set, {bool none = false}) {
    Widget dot(Color? c, {Widget? child, VoidCallback? onTap}) => GestureDetector(
      onTap:
          onTap ??
          () {
            set(c);
            commit();
          },
      child: Container(
        width: 34,
        height: 34,
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: c,
          shape: BoxShape.circle,
          border: Border.all(
            color: cur == c && child?.key != const ValueKey('pick') ? Colors.cyanAccent : Colors.white24,
            width: cur == c && child?.key != const ValueKey('pick') ? 3 : 1,
          ),
        ),
        child: child,
      ),
    );
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          dot(
            null,
            child: const Icon(Icons.colorize, size: 18, key: ValueKey('pick')),
            onTap: () async {
              final c = await pickColor(cur ?? Colors.white);
              if (c != null) {
                set(c);
                commit();
              }
            },
          ),
          if (none) dot(null, child: const Icon(Icons.block, size: 18)),
          for (final c in palette) dot(c),
        ],
      ),
    );
  }

  Widget toggle(String label, bool v, void Function(bool) set) => FilterChip(
    label: Text(label),
    selected: v,
    onSelected: (x) {
      set(x);
      commit();
    },
  );

  Widget tool(IconData icon, String label, VoidCallback onTap, {String? panelKey, bool active = false}) {
    final on = active || (panelKey != null && panel == panelKey);
    return InkWell(
      onTap: panelKey == null ? onTap : () => setState(() => panel = panel == panelKey ? null : panelKey),
      child: Container(
        width: 74,
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: on ? Colors.cyanAccent : Colors.white70, size: 26),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: on ? Colors.cyanAccent : Colors.white70),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- Tool strips ----------

  List<Widget> commonLayerTools(Layer l) => [
    tool(Icons.opacity, 'Opacity', () {}, panelKey: 'opacity'),
    tool(Icons.rotate_right, 'Rotate', () {}, panelKey: 'rotate'),
    tool(Icons.open_with, 'Position', () {}, panelKey: 'position'),
    tool(Icons.center_focus_strong, 'Align', () {}, panelKey: 'relpos'),
    tool(Icons.crop_rotate, 'Perspective', () {}, panelKey: 'persp'),
    tool(Icons.threed_rotation, '3D rotate', () {}, panelKey: 'rot3d'),
    tool(Icons.flip, 'Flip', () {}, panelKey: 'flip'),
    tool(Icons.copy, 'Copy', duplicateSel),
    tool(Icons.flip_to_front, 'To front', () => moveSel(1)),
    tool(Icons.flip_to_back, 'To back', () => moveSel(-1)),
    tool(l.locked ? Icons.lock : Icons.lock_open, l.locked ? 'Unlock' : 'Lock', () {
      l.locked = !l.locked;
      commit();
    }),
    tool(Icons.delete_outline, 'Delete', deleteSel),
  ];

  List<Widget> textTools(Layer l) => [
    tool(Icons.edit, 'Edit', () => editText(l)),
    tool(Icons.font_download, 'Font', () => pickFont(l)),
    tool(Icons.format_size, 'Size', () {}, panelKey: 'size'),
    tool(Icons.format_color_fill, 'Color', () {}, panelKey: 'color'),
    tool(Icons.gradient, 'Gradient', () {}, panelKey: 'gradient'),
    tool(Icons.texture, 'Texture', () {}, panelKey: 'texture'),
    tool(Icons.format_bold, 'Style', () {}, panelKey: 'style'),
    tool(Icons.format_align_center, 'Align text', () {}, panelKey: 'align'),
    tool(Icons.space_bar, 'Spacing', () {}, panelKey: 'spacing'),
    tool(Icons.format_line_spacing, 'Line spacing', () {}, panelKey: 'lineh'),
    tool(Icons.looks, 'Curve', () {}, panelKey: 'curve'),
    tool(Icons.format_shapes, 'Background', () {}, panelKey: 'textbg'),
    tool(Icons.border_color, 'Stroke', () {}, panelKey: 'stroke'),
    tool(Icons.blur_on, 'Shadow', () {}, panelKey: 'shadow'),
    tool(Icons.blur_circular, 'Inner shadow', () {}, panelKey: 'inner'),
    tool(Icons.layers, 'Emboss', () {}, panelKey: 'emboss'),
    tool(Icons.view_in_ar, '3D text', () {}, panelKey: 'depth'),
    tool(Icons.wb_shade, '3D shadow', () {}, panelKey: 'floor'),
    tool(Icons.water, 'Reflection', () {}, panelKey: 'reflect'),
    tool(Icons.bookmark_add, 'Save style', () async {
      userStyles.add(styleOf(l));
      await saveUserStyles(userStyles);
      toast('Style saved to Styles tab');
      setState(() {});
    }),
    ...commonLayerTools(l),
  ];

  List<Widget> shapeTools(Layer l) => [
    if (l.shape == ShapeKind.bezier)
      tool(Icons.timeline, 'Edit points', () => setState(() => editPoints = !editPoints), active: editPoints),
    tool(Icons.category, 'Shape', () {}, panelKey: 'shapekind'),
    tool(Icons.aspect_ratio, 'Size', () {}, panelKey: 'shapesize'),
    tool(Icons.format_color_fill, 'Color', () {}, panelKey: 'color'),
    tool(Icons.gradient, 'Gradient', () {}, panelKey: 'gradient'),
    tool(Icons.texture, 'Texture', () {}, panelKey: 'texture'),
    tool(Icons.border_color, 'Stroke', () {}, panelKey: 'stroke'),
    tool(Icons.blur_on, 'Shadow', () {}, panelKey: 'shadow'),
    ...commonLayerTools(l),
  ];

  List<Widget> imageTools(Layer l) => [
    tool(Icons.auto_fix_high, 'Remove BG', () => eraseBackground(l.imageId, (id) => l.imageId = id)),
    tool(Icons.crop, 'Crop', () => cropImageLayer(l)),
    tool(Icons.swap_horiz, 'Replace', () => replaceImage(l)),
    tool(Icons.photo_size_select_large, 'Size', () {}, panelKey: 'imgsize'),
    tool(Icons.filter, 'Filters', () {}, panelKey: 'imgfilter'),
    ...commonLayerTools(l),
  ];

  List<Widget> stripFor() {
    final l = sel;
    switch (tab) {
      case Tab.styles:
        return [
          tool(Icons.folder_open, 'My projects', () => menu('exit')),
          for (final (i, s) in [...builtinStyles, ...userStyles].indexed)
            stylePreview(s, i >= builtinStyles.length ? i - builtinStyles.length : null),
        ];
      case Tab.text:
        if (l != null && l.kind == LayerKind.text) return textTools(l);
        return [
          tool(Icons.text_fields, 'Add text', addTextDialog),
          tool(Icons.format_quote, 'Quote', addQuote),
          tool(Icons.emoji_emotions, 'Emoji', addSticker),
        ];
      case Tab.elements:
        if (l != null && l.kind == LayerKind.shape) return shapeTools(l);
        if (l != null && l.kind == LayerKind.image) return imageTools(l);
        if (l != null && l.kind == LayerKind.drawing) {
          return [
            tool(Icons.brush, 'Draw more', startDrawing),
            tool(Icons.opacity, 'Opacity', () {}, panelKey: 'opacity'),
            tool(Icons.delete_outline, 'Delete', deleteSel),
          ];
        }
        return [
          tool(Icons.emoji_emotions, 'Stickers', addSticker),
          tool(Icons.add_photo_alternate, 'Import', () => addImageLayer(ImageSource.gallery)),
          tool(Icons.photo_camera, 'Camera', () => addImageLayer(ImageSource.camera)),
          tool(Icons.brush, 'Draw', startDrawing),
          tool(Icons.category, 'Shapes', pickShape),
          tool(Icons.gesture, 'Bezier', () => addShape(ShapeKind.bezier)),
          tool(Icons.arrow_forward, 'Arrow', () => addShape(ShapeKind.arrow)),
          tool(Icons.horizontal_rule, 'Line', () => addShape(ShapeKind.line)),
        ];
      case Tab.background:
        return [
          tool(Icons.format_color_fill, 'Color', () {}, panelKey: 'bgcolor'),
          tool(Icons.grid_on, 'Transparent', () {
            doc
              ..bgColor = Colors.transparent
              ..bgGradientEnd = null
              ..bgImageId = null;
            commit();
          }),
          tool(Icons.photo_size_select_large, 'Image size', canvasSizeDialog),
          tool(Icons.crop, 'Crop', cropBackground),
          tool(Icons.fit_screen, 'Fit', () {}, panelKey: 'bgfit'),
          tool(Icons.aspect_ratio, 'Match photo', matchPhoto),
          tool(Icons.image, 'Gallery', () => setBackgroundPhoto(ImageSource.gallery)),
          tool(Icons.photo_camera, 'Camera', () => setBackgroundPhoto(ImageSource.camera)),
          tool(
            Icons.auto_fix_high,
            'Remove BG',
            () => eraseBackground(doc.bgImageId, (id) {
              doc.bgImageId = id;
              // The default white would hide the cut-out; a color the user picked stays.
              if (doc.bgColor == Colors.white && doc.bgGradientEnd == null) doc.bgColor = Colors.transparent;
            }),
          ),
          tool(Icons.rotate_90_degrees_cw, 'Rotate', rotateBackground),
          tool(Icons.flip, 'Flip H', () {
            doc.bgFlipX = !doc.bgFlipX;
            commit();
          }),
          tool(Icons.flip, 'Flip V', () {
            doc.bgFlipY = !doc.bgFlipY;
            commit();
          }),
          tool(Icons.crop_square, 'Border', () {}, panelKey: 'border'),
          tool(Icons.hide_image, 'Remove photo', () {
            doc.bgImageId = null;
            commit();
          }),
        ];
      case Tab.effects:
        return [
          tool(Icons.filter, 'Filters', () {}, panelKey: 'filters'),
          for (final e in effectSliders.entries) tool(e.value.$1, e.key, () {}, panelKey: 'fx:${e.key}'),
          tool(Icons.blur_linear, 'Stripes', () {}, panelKey: 'stripes'),
          tool(Icons.restart_alt, 'Reset', () {
            doc.adjust = Adjust();
            commit();
          }),
        ];
    }
  }

  Widget stylePreview(Map<String, dynamic> style, int? userIndex) {
    final pl = Layer(kind: LayerKind.text, text: 'Abc', fontSize: 60);
    applyStyle(pl, style);
    pl.fontSize = 60;
    return GestureDetector(
      onTap: () {
        final l = sel;
        if (l != null && l.kind == LayerKind.text) {
          final size = l.fontSize;
          applyStyle(l, style);
          l.fontSize = size;
          commit();
        } else {
          final n = newText('New Text');
          final size = n.fontSize;
          applyStyle(n, style);
          n.fontSize = size;
          addLayer(n);
        }
      },
      onLongPress: userIndex == null
          ? null
          : () async {
              userStyles.removeAt(userIndex);
              await saveUserStyles(userStyles);
              toast('Style deleted');
              setState(() {});
            },
      child: Container(
        width: 96,
        margin: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: const Color(0xFF3A4048), borderRadius: BorderRadius.circular(8)),
        child: FittedBox(
          child: Padding(padding: const EdgeInsets.all(4), child: textLayer(pl)),
        ),
      ),
    );
  }

  Widget filterChips(String current, void Function(String) set) => SizedBox(
    height: 40,
    child: ListView(
      scrollDirection: Axis.horizontal,
      children: [
        for (final f in filterPresets.keys)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: ChoiceChip(
              label: Text(f),
              selected: current == f,
              onSelected: (_) {
                set(f);
                commit();
              },
            ),
          ),
      ],
    ),
  );

  // ---------- Panels ----------

  Widget? panelBody() {
    final l = sel;
    final p = panel;
    if (p == null) return null;
    if (p == 'draw') {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              toggle('Eraser', eraser, (v) => setState(() => eraser = v)),
              const Spacer(),
              FilledButton.icon(icon: const Icon(Icons.check), label: const Text('Done'), onPressed: stopDrawing),
            ],
          ),
          sl('Brush size', brushSize, 1, doc.width / 10, (v) => brushSize = v),
          colors(brushColor, (c) => setState(() => brushColor = c ?? brushColor)),
        ],
      );
    }
    if (p == 'bgcolor') {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Color'),
          colors(doc.bgColor, (c) => doc.bgColor = c ?? doc.bgColor),
          const SizedBox(height: 6),
          const Text('Gradient end (optional)'),
          colors(doc.bgGradientEnd, (c) => doc.bgGradientEnd = c, none: true),
        ],
      );
    }
    if (p == 'border') {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          sl('Width', doc.borderWidth, 0, doc.width / 10, (v) => doc.borderWidth = v),
          colors(doc.borderColor, (c) => doc.borderColor = c ?? doc.borderColor),
        ],
      );
    }
    if (p == 'bgfit') {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('How the photo fills the canvas'),
          Wrap(
            spacing: 6,
            children: [
              for (final (f, label) in const [
                (BgFit.fill, 'Fill (crop)'),
                (BgFit.fit, 'Fit'),
                (BgFit.blur, 'Fit + blur'),
                (BgFit.stretch, 'Stretch'),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: doc.bgFit == f,
                  onSelected: (_) {
                    doc.bgFit = f;
                    commit();
                  },
                ),
            ],
          ),
        ],
      );
    }
    if (p == 'filters') {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          filterChips(doc.adjust.filter, (f) => doc.adjust.filter = f),
          sl('Strength', doc.adjust.filterStrength * 100, 0, 100, (v) => doc.adjust.filterStrength = v / 100, suffix: '%'),
        ],
      );
    }
    if (p.startsWith('fx:')) {
      final e = effectSliders[p.substring(3)]!;
      return sl(p.substring(3), e.$2(doc.adjust), e.$3, e.$4, (v) => e.$5(doc.adjust, v), dec: 2);
    }
    if (p == 'stripes') {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          sl('Opacity', doc.adjust.stripes, 0, 1, (v) => doc.adjust.stripes = v, dec: 2),
          sl('Spacing', doc.adjust.stripeSpacing, 4, doc.width / 10, (v) => doc.adjust.stripeSpacing = v),
        ],
      );
    }
    if (l == null) return null;
    final isText = l.kind == LayerKind.text;
    switch (p) {
      case 'opacity':
        return sl('Opacity', l.opacity * 100, 0, 100, (v) => l.opacity = v / 100, suffix: '%');
      case 'rotate':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl(
              'Rotate',
              math.atan2(math.sin(l.rotation), math.cos(l.rotation)) * 180 / math.pi,
              -180,
              180,
              (v) => l.rotation = v * math.pi / 180,
              suffix: '°',
            ),
            sl('Scale', l.scale, .05, 5, (v) => l.scale = v, dec: 2),
          ],
        );
      case 'position':
        final step = doc.width / 200;
        void nudge(double dx, double dy) {
          l.x += dx;
          l.y += dy;
          commit();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => nudge(-step, 0)),
                IconButton(icon: const Icon(Icons.arrow_upward), onPressed: () => nudge(0, -step)),
                IconButton(icon: const Icon(Icons.arrow_downward), onPressed: () => nudge(0, step)),
                IconButton(icon: const Icon(Icons.arrow_forward), onPressed: () => nudge(step, 0)),
              ],
            ),
            sl('X', l.x, 0, doc.width, (v) => l.x = v),
            sl('Y', l.y, 0, doc.height, (v) => l.y = v),
          ],
        );
      case 'relpos':
        // Measured on tap: a size read during build can be stale.
        Size s() => layerSize(l);
        void put({double? x, double? y}) {
          if (x != null) l.x = x;
          if (y != null) l.y = y;
          commit();
        }
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 6,
          children: [
            ActionChip(
              avatar: const Icon(Icons.align_horizontal_left),
              label: const Text('Left'),
              onPressed: () => put(x: s().width / 2),
            ),
            ActionChip(
              avatar: const Icon(Icons.align_horizontal_center),
              label: const Text('Center H'),
              onPressed: () => put(x: doc.width / 2),
            ),
            ActionChip(
              avatar: const Icon(Icons.align_horizontal_right),
              label: const Text('Right'),
              onPressed: () => put(x: doc.width - s().width / 2),
            ),
            ActionChip(
              avatar: const Icon(Icons.align_vertical_top),
              label: const Text('Top'),
              onPressed: () => put(y: s().height / 2),
            ),
            ActionChip(
              avatar: const Icon(Icons.align_vertical_center),
              label: const Text('Center V'),
              onPressed: () => put(y: doc.height / 2),
            ),
            ActionChip(
              avatar: const Icon(Icons.align_vertical_bottom),
              label: const Text('Bottom'),
              onPressed: () => put(y: doc.height - s().height / 2),
            ),
          ],
        );
      case 'flip':
        return Wrap(
          spacing: 8,
          children: [
            toggle('Flip horizontal', l.flipX, (v) => l.flipX = v),
            toggle('Flip vertical', l.flipY, (v) => l.flipY = v),
          ],
        );
      case 'rot3d':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Rotate X', l.rotX, -80, 80, (v) => l.rotX = v, suffix: '°'),
            sl('Rotate Y', l.rotY, -80, 80, (v) => l.rotY = v, suffix: '°'),
          ],
        );
      case 'persp':
        const names = ['Top left', 'Top right', 'Bottom right', 'Bottom left'];
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 4,
              children: [
                for (var i = 0; i < 4; i++)
                  ChoiceChip(
                    label: Text(names[i]),
                    selected: perspCorner == i,
                    onSelected: (_) => setState(() => perspCorner = i),
                  ),
                ActionChip(
                  label: const Text('Reset'),
                  onPressed: () {
                    l.persp = List.filled(8, 0.0);
                    commit();
                  },
                ),
              ],
            ),
            sl('Horizontal', l.persp[perspCorner * 2] * 100, -60, 60, (v) => l.persp[perspCorner * 2] = v / 100),
            sl('Vertical', l.persp[perspCorner * 2 + 1] * 100, -60, 60, (v) => l.persp[perspCorner * 2 + 1] = v / 100),
          ],
        );
      case 'size':
        return sl('Font size', l.fontSize, 8, doc.width / 2, (v) => l.fontSize = v);
      case 'color':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (l.kind == LayerKind.shape && !isOpenShape(l.shape))
              Align(alignment: Alignment.centerLeft, child: toggle('Filled', l.fill, (v) => l.fill = v)),
            colors(l.color, (c) => l.color = c ?? l.color),
          ],
        );
      case 'gradient':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Gradient: top uses Color, pick bottom color (⊘ = off)'),
            colors(l.gradientEnd, (c) => l.gradientEnd = c, none: true),
          ],
        );
      case 'texture':
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.image),
              label: const Text('Pick texture photo'),
              onPressed: () async {
                final b = await pickImage(ImageSource.gallery, maxSide: 1200);
                if (b == null) return;
                l.textureId = putImage(b.$1);
                commit();
              },
            ),
            const SizedBox(width: 8),
            if (l.textureId != null)
              OutlinedButton(
                onPressed: () {
                  l.textureId = null;
                  commit();
                },
                child: const Text('Remove'),
              ),
          ],
        );
      case 'style':
        return Wrap(
          spacing: 8,
          children: [
            toggle('Bold', l.bold, (v) => l.bold = v),
            toggle('Italic', l.italic, (v) => l.italic = v),
            toggle('Underline', l.underline, (v) => l.underline = v),
          ],
        );
      case 'align':
        return SegmentedButton<TextAlign>(
          segments: const [
            ButtonSegment(value: TextAlign.left, icon: Icon(Icons.format_align_left)),
            ButtonSegment(value: TextAlign.center, icon: Icon(Icons.format_align_center)),
            ButtonSegment(value: TextAlign.right, icon: Icon(Icons.format_align_right)),
            ButtonSegment(value: TextAlign.justify, icon: Icon(Icons.format_align_justify)),
          ],
          selected: {l.align},
          onSelectionChanged: (s) {
            l.align = s.first;
            commit();
          },
        );
      case 'spacing':
        return sl('Letter spacing', l.letterSpacing, -l.fontSize * .2, l.fontSize, (v) => l.letterSpacing = v);
      case 'lineh':
        return sl('Line spacing', l.lineHeight, .6, 3, (v) => l.lineHeight = v, dec: 2);
      case 'curve':
        return sl('Curve', l.curve, -100, 100, (v) => l.curve = v);
      case 'textbg':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            colors(l.bgColor, (c) => l.bgColor = c, none: true),
            sl('Padding', l.bgPadding, 0, l.fontSize, (v) => l.bgPadding = v),
            sl('Corner radius', l.bgRadius, 0, l.fontSize, (v) => l.bgRadius = v),
          ],
        );
      case 'stroke':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Width', l.strokeWidth, 0, isText ? l.fontSize / 5 : 60, (v) => l.strokeWidth = v, dec: 1),
            colors(l.kind == LayerKind.shape && (isOpenShape(l.shape) || !l.fill) ? l.color : l.strokeColor, (c) {
              if (c == null) return;
              if (l.kind == LayerKind.shape && (isOpenShape(l.shape) || !l.fill)) {
                l.color = c;
              } else {
                l.strokeColor = c;
              }
            }),
          ],
        );
      case 'shadow':
        final m = isText ? l.fontSize / 2 : 100.0;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Blur', l.shadowBlur, 0, m, (v) => l.shadowBlur = v),
            sl('Offset X', l.shadowDx, -m, m, (v) => l.shadowDx = v),
            sl('Offset Y', l.shadowDy, -m, m, (v) => l.shadowDy = v),
            colors(l.shadowColor, (c) => l.shadowColor = c ?? l.shadowColor),
          ],
        );
      case 'inner':
        final m = l.fontSize / 4;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Blur', l.innerBlur, 0, m, (v) => l.innerBlur = v),
            sl('Offset X', l.innerDx, -m, m, (v) => l.innerDx = v),
            sl('Offset Y', l.innerDy, -m, m, (v) => l.innerDy = v),
            colors(l.innerColor, (c) => l.innerColor = c ?? l.innerColor),
          ],
        );
      case 'emboss':
        return sl('Emboss', l.emboss, 0, 1, (v) => l.emboss = v, dec: 2);
      case 'depth':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Depth', l.depth, 0, l.fontSize / 2, (v) => l.depth = v),
            sl('Angle', l.depthAngle, 0, 360, (v) => l.depthAngle = v, suffix: '°'),
            colors(l.depthColor, (c) => l.depthColor = c ?? l.depthColor),
          ],
        );
      case 'floor':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Opacity', l.floorShadow, 0, 1, (v) => l.floorShadow = v, dec: 2),
            sl('Lean', l.floorSkew, -2, 2, (v) => l.floorSkew = v, dec: 2),
            colors(l.floorColor, (c) => l.floorColor = c ?? l.floorColor),
          ],
        );
      case 'reflect':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Opacity', l.reflection, 0, 1, (v) => l.reflection = v, dec: 2),
            sl('Gap', l.reflectionGap, 0, l.fontSize, (v) => l.reflectionGap = v),
          ],
        );
      case 'shapekind':
        return Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final k in ShapeKind.values)
              ChoiceChip(
                label: Text(k.name),
                selected: l.shape == k,
                onSelected: (_) {
                  l.shape = k;
                  commit();
                },
              ),
          ],
        );
      case 'shapesize':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Width', l.width, 10, doc.width * 1.5, (v) => l.width = v),
            sl('Height', l.height, 10, doc.height * 1.5, (v) => l.height = v),
            if (l.shape == ShapeKind.roundedRect)
              sl('Corners', l.cornerRadius, 0, math.min(l.width, l.height) / 2, (v) => l.cornerRadius = v),
          ],
        );
      case 'imgsize':
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            sl('Width', l.imageWidth, 20, doc.width * 1.5, (v) => l.imageWidth = v),
            sl('Corners', l.imageRadius, 0, l.imageWidth / 2, (v) => l.imageRadius = v),
          ],
        );
      case 'imgfilter':
        return filterChips(l.imageFilter, (f) => l.imageFilter = f);
    }
    return null;
  }

  // ---------- Layers sheet ----------

  void showLayers() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          final items = doc.layers.reversed.toList();
          String label(Layer l) => switch (l.kind) {
            LayerKind.text => l.text.replaceAll('\n', ' '),
            LayerKind.shape => 'Shape: ${l.shape.name}',
            LayerKind.image => 'Image',
            LayerKind.drawing => 'Drawing',
          };
          return SafeArea(
            child: ReorderableListView(
              header: const ListTile(title: Text('Layers (top first) — drag to reorder')),
              onReorderItem: (a, b) {
                final l = items.removeAt(a);
                items.insert(b, l);
                doc.layers = items.reversed.toList();
                commit();
                set(() {});
              },
              children: [
                for (final l in items)
                  ListTile(
                    key: ValueKey(l.id),
                    selected: l.id == selId,
                    title: Text(label(l), maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () {
                      select(l);
                      Navigator.pop(ctx);
                    },
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: Icon(l.visible ? Icons.visibility : Icons.visibility_off),
                          onPressed: () {
                            l.visible = !l.visible;
                            commit();
                            set(() {});
                          },
                        ),
                        IconButton(
                          icon: Icon(l.locked ? Icons.lock : Icons.lock_open),
                          onPressed: () {
                            l.locked = !l.locked;
                            commit();
                            set(() {});
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () {
                            doc.layers.remove(l);
                            if (selId == l.id) _deselect();
                            commit();
                            set(() {});
                          },
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ---------- Build ----------

  Widget canvasArea() {
    final transparent = doc.bgColor.a < 1 || (doc.bgGradientEnd?.a ?? 1) < 1;
    Widget c = FittedBox(
      child: GestureDetector(
        onTap: () => setState(() {
          if (!drawing) {
            selId = null;
            panel = null;
            editPoints = false;
          }
        }),
        onScaleStart: zoom ? null : _scaleStart,
        onScaleUpdate: zoom ? null : _scaleUpdate,
        onScaleEnd: zoom ? null : (_) => commit(),
        child: Stack(
          key: canvasKey,
          clipBehavior: Clip.none,
          children: [
            if (transparent) Positioned.fill(child: CustomPaint(painter: Checkerboard())),
            RepaintBoundary(
              key: boundary,
              child: canvasView(
                doc,
                selectedId: drawing ? null : selId,
                editPoints: editPoints,
                onTap: select,
                onPointerDown: (l) {
                  // Only the first finger picks the layer, so a pinch can't switch selection.
                  if (_pointers == 0 && !drawing && !editPoints && l.id != selId) select(l);
                },
                onDoubleTap: (l) => l.kind == LayerKind.text ? editText(l) : null,
                onPointDrag: _pointDrag,
              ),
            ),
            if (grid)
              Positioned.fill(
                child: IgnorePointer(child: CustomPaint(painter: GridPainter())),
              ),
            if (sel != null && handlePos(sel!) != null) _handle(sel!, handlePos(sel!)!),
          ],
        ),
      ),
    );
    c = Listener(
      onPointerDown: (_) => _pointers++,
      onPointerUp: (_) => _pointers = math.max(0, _pointers - 1),
      onPointerCancel: (_) => _pointers = math.max(0, _pointers - 1),
      child: c,
    );
    c = Padding(
      padding: const EdgeInsets.all(12),
      child: Center(child: c),
    );
    if (zoom) c = InteractiveViewer(maxScale: 8, child: c);
    return Container(color: const Color(0xFF15181C), child: c);
  }

  Widget _handle(Layer l, Offset p) {
    final r = math.min(doc.width, doc.height) / 22;
    return Positioned(
      left: p.dx - r,
      top: p.dy - r,
      child: GestureDetector(
        onPanStart: (d) => _handleStart(l, d),
        onPanUpdate: (d) => _handleUpdate(l, d),
        onPanEnd: (_) => commit(),
        child: Container(
          width: r * 2,
          height: r * 2,
          decoration: BoxDecoration(
            color: Colors.cyanAccent,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.black54, width: r / 8),
          ),
          child: Icon(Icons.open_in_full, size: r * 1.1, color: Colors.black87),
        ),
      ),
    );
  }

  Future<bool> _confirmLeave() async {
    if (!dirty) return true;
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save changes?'),
        content: const Text('Your work is also kept in autosave.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'discard'), child: const Text('Discard')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
        ],
      ),
    );
    if (r == 'save') return saveProj(); // a failed save must not close the editor
    return r != null;
  }

  @override
  Widget build(BuildContext context) {
    final l = sel;
    if (fullscreen) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (_, _) => setState(() => fullscreen = false),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: GestureDetector(
            onTap: () => setState(() => fullscreen = false),
            child: SafeArea(
              child: Center(
                child: FittedBox(child: IgnorePointer(child: canvasView(doc))),
              ),
            ),
          ),
        ),
      );
    }
    final body = panelBody();
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) {
          dirty = false;
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Row(
            children: [
              IconButton(tooltip: 'Add text', icon: const Icon(Icons.add), onPressed: addTextDialog),
              IconButton(tooltip: 'Save project', icon: const Icon(Icons.save_outlined), onPressed: saveProj),
              IconButton(tooltip: 'Share', icon: const Icon(Icons.share), onPressed: () => exportDialog(share: true)),
              IconButton(tooltip: 'Quote', icon: const Icon(Icons.format_quote), onPressed: addQuote),
            ],
          ),
          actions: [
            PopupMenuButton<String>(
              onSelected: menu,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'gallery', child: Text('Use photo from gallery')),
                PopupMenuItem(value: 'camera', child: Text('Use photo from camera')),
                PopupMenuItem(value: 'fullscreen', child: Text('Full screen preview')),
                PopupMenuItem(value: 'export', child: Text('Export image')),
                PopupMenuItem(value: 'size', child: Text('Image size')),
                PopupMenuItem(value: 'recover', child: Text('Recover autosave')),
                PopupMenuItem(value: 'open', child: Text('Open project file (.plab)')),
                PopupMenuItem(value: 'exportProject', child: Text('Export project file')),
                PopupMenuItem(value: 'about', child: Text('About')),
                PopupMenuItem(value: 'exit', child: Text('Exit')),
              ],
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(44),
            child: SizedBox(
              height: 44,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(
                    tooltip: 'Edit',
                    icon: const Icon(Icons.edit),
                    onPressed: l?.kind == LayerKind.text ? () => editText(l!) : null,
                  ),
                  IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete), onPressed: l == null ? null : deleteSel),
                  IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo), onPressed: past.length > 1 ? undo : null),
                  IconButton(tooltip: 'Redo', icon: const Icon(Icons.redo), onPressed: future.isNotEmpty ? redo : null),
                  IconButton(
                    tooltip: 'Zoom',
                    icon: Icon(Icons.zoom_in, color: zoom ? Colors.cyanAccent : null),
                    onPressed: () => setState(() => zoom = !zoom),
                  ),
                  IconButton(
                    tooltip: 'Grid',
                    icon: Icon(Icons.grid_4x4, color: grid ? Colors.cyanAccent : null),
                    onPressed: () => setState(() => grid = !grid),
                  ),
                  IconButton(tooltip: 'Layers', icon: const Icon(Icons.layers), onPressed: showLayers),
                ],
              ),
            ),
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (busy) const LinearProgressIndicator(),
              Expanded(child: canvasArea()),
              if (body != null)
                Container(
                  color: const Color(0xFF262B31),
                  padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
                  constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .3),
                  child: SingleChildScrollView(
                    // Sliders stay a usable width on tablets instead of stretching edge to edge.
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 720),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Align(
                              alignment: Alignment.centerRight,
                              child: IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.keyboard_arrow_down),
                                onPressed: () => setState(() {
                                  panel = null;
                                  stopDrawing();
                                }),
                              ),
                            ),
                            body,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              Container(
                color: const Color(0xFF1F2328),
                height: 76,
                child: ListView(scrollDirection: Axis.horizontal, children: stripFor()),
              ),
            ],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          height: 62,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
          selectedIndex: tab.index,
          onDestinationSelected: (i) => setState(() {
            tab = Tab.values[i];
            panel = null;
            stopDrawing();
          }),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.style), label: 'Styles'),
            NavigationDestination(icon: Icon(Icons.text_fields), label: 'Text'),
            NavigationDestination(icon: Icon(Icons.interests), label: 'Elements'),
            NavigationDestination(icon: Icon(Icons.wallpaper), label: 'Background'),
            NavigationDestination(icon: Icon(Icons.auto_fix_normal), label: 'Effects'),
          ],
        ),
      ),
    );
  }
}
