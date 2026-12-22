import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' hide Layer;
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

import 'models.dart';

/// Fonts the user imported from .ttf/.otf files (loaded at startup).
final Set<String> customFonts = {};

const googleFontNames = [
  'Roboto',
  'Montserrat',
  'Bebas Neue',
  'Anton',
  'Oswald',
  'Lobster',
  'Pacifico',
  'Dancing Script',
  'Great Vibes',
  'Satisfy',
  'Permanent Marker',
  'Bangers',
  'Righteous',
  'Abril Fatface',
  'Playfair Display',
  'Cinzel',
  'Russo One',
  'Black Ops One',
  'Monoton',
  'Press Start 2P',
  'Orbitron',
  'Shadows Into Light',
  'Caveat',
  'Kaushan Script',
  'Alfa Slab One',
  'Bungee',
  'Fredoka',
  'Poppins',
  'Lato',
  'Raleway',
  'Merriweather',
  'Amatic SC',
  'Sacramento',
  'Creepster',
  'Special Elite',
  'Audiowide',
  'Teko',
  'Rubik Mono One',
  'Yellowtail',
  'Courgette',
  'Bree Serif',
  'Zilla Slab',
  'Noto Nastaliq Urdu',
  'Noto Naskh Arabic',
  'Tiro Devanagari Hindi',
];

TextStyle fontStyle(String font, TextStyle base) {
  // Roboto is the phone's own UI font: no download needed (and works offline).
  if (font == 'Roboto' && !customFonts.contains(font)) return base;
  if (font.isEmpty || customFonts.contains(font)) return base.copyWith(fontFamily: font.isEmpty ? null : font);
  try {
    return GoogleFonts.getFont(font, textStyle: base);
  } catch (_) {
    return base;
  }
}

// ---------- Textures (decoded lazily, repaint when ready) ----------

final Map<String, ui.Image> _textures = {};
final textureTick = ValueNotifier(0);

ui.Image? texture(String? id) {
  if (id == null) return null;
  final t = _textures[id];
  if (t != null) return t;
  final bytes = imageStore[id];
  if (bytes != null && !_textures.containsKey('loading:$id')) {
    _textures['loading:$id'] = _placeholder;
    decodeImageFromList(bytes).then((im) {
      _textures[id] = im;
      textureTick.value++;
    }, onError: (Object e) => debugPrint('Texture $id unreadable: $e'));
  }
  return null;
}

/// Frees images of closed projects; without this every edited photo stays in memory until the app is killed.
void releaseImages(Set<String> keep) {
  imageStore.removeWhere((id, _) => !keep.contains(id));
  _textures.removeWhere((id, _) => !keep.contains(id));
  layerKeys.clear();
}

final ui.Image _placeholder = (() {
  final r = ui.PictureRecorder();
  Canvas(r);
  return r.endRecording().toImageSync(1, 1);
})();

Shader coverShader(ui.Image im, Rect r) {
  final s = math.max(r.width / im.width, r.height / im.height);
  final m = Matrix4.identity()
    ..translateByDouble(r.left, r.top, 0, 1)
    ..scaleByDouble(s, s, 1, 1);
  return ImageShader(im, TileMode.repeated, TileMode.repeated, m.storage);
}

// ---------- Text ----------

TextStyle textBaseStyle(Layer l) => fontStyle(
  l.font,
  TextStyle(
    fontSize: l.fontSize,
    letterSpacing: l.letterSpacing,
    height: l.lineHeight,
    fontWeight: l.bold ? FontWeight.bold : FontWeight.w400,
    fontStyle: l.italic ? FontStyle.italic : FontStyle.normal,
    decoration: l.underline ? TextDecoration.underline : null,
  ),
);

/// Text whose first letter is Hebrew/Arabic-script (Urdu, Persian...) reads right to left.
bool isRtl(String t) => RegExp(r'^[^A-Za-z\u00C0-\u024F\u0900-\u097F]*[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFC]').hasMatch(t);

/// Lays out a text layer once (straight or curved) and can draw it with any paint.
class TextShape {
  final Layer l;
  final TextStyle base;
  late Size size; // content size
  // Curved layout
  final _chars = <String>[];
  final _pos = <Offset>[];
  final _rot = <double>[];
  final _w = <double>[];
  double _h = 0;

  TextShape(this.l) : base = textBaseStyle(l) {
    if (l.curve == 0 || l.text.isEmpty) {
      size = _tp(l.text, Paint()).size;
      return;
    }
    final text = l.text.replaceAll('\n', ' ');
    // Joined scripts are placed word by word (their letters must stay connected), others by
    // whole characters so emoji and accents don't split.
    final units = isRtl(text) ? text.split(' ').reversed.expand((w) => [' ', w]).skip(1) : text.characters;
    for (final ch in units) {
      final tp = _tp(ch, Paint());
      _chars.add(ch);
      _w.add(tp.width);
      _h = math.max(_h, tp.height);
    }
    final total = _w.fold(0.0, (a, b) => a + b);
    final a = (l.curve.abs() / 100) * 2 * math.pi * .95;
    final rad = total / a;
    final up = l.curve > 0;
    var cum = 0.0, minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
    for (var i = 0; i < _chars.length; i++) {
      final t = -a / 2 + (cum + _w[i] / 2) / rad;
      cum += _w[i];
      final p = up ? Offset(rad * math.sin(t), -rad * math.cos(t)) : Offset(rad * math.sin(t), rad * math.cos(t));
      _pos.add(p);
      _rot.add(up ? t : -t);
      final ext = math.max(_w[i], _h) / 2 * 1.42;
      minX = math.min(minX, p.dx - ext);
      maxX = math.max(maxX, p.dx + ext);
      minY = math.min(minY, p.dy - ext);
      maxY = math.max(maxY, p.dy + ext);
    }
    for (var i = 0; i < _pos.length; i++) {
      _pos[i] -= Offset(minX, minY);
    }
    size = Size(maxX - minX, maxY - minY);
  }

  TextPainter _tp(String t, Paint p) => TextPainter(
    text: TextSpan(
      text: t,
      style: base.copyWith(foreground: p, decorationColor: p.color),
    ),
    textAlign: l.align,
    textDirection: isRtl(t) ? TextDirection.rtl : TextDirection.ltr,
  )..layout();

  void draw(Canvas c, Paint p, Offset at) {
    if (_chars.isEmpty) {
      _tp(l.text, p).paint(c, at);
      return;
    }
    for (var i = 0; i < _chars.length; i++) {
      c.save();
      c.translate(at.dx + _pos[i].dx, at.dy + _pos[i].dy);
      c.rotate(_rot[i]);
      _tp(_chars[i], p).paint(c, Offset(-_w[i] / 2, -_h / 2));
      c.restore();
    }
  }
}

class TextBox {
  final TextShape shape;
  final EdgeInsets pad;
  TextBox(this.shape, this.pad);
  Size get size => Size(shape.size.width + pad.horizontal, shape.size.height + pad.vertical);
  Offset get origin => Offset(pad.left, pad.top);
}

TextBox textBox(Layer l) {
  final sh = TextShape(l);
  final ch = sh.size.height;
  final m =
      l.strokeWidth +
      l.depth +
      math.max(l.shadowDx.abs(), l.shadowDy.abs()) +
      l.shadowBlur * 1.5 +
      l.innerBlur +
      8 +
      (l.bgColor != null ? l.bgPadding : 0);
  final floorX = l.floorShadow > 0 ? l.floorSkew.abs() * ch * .5 : 0.0;
  return TextBox(
    sh,
    EdgeInsets.fromLTRB(
      m + (l.floorSkew > 0 ? 0 : floorX),
      m,
      m + (l.floorSkew > 0 ? floorX : 0),
      m + (l.reflection > 0 ? ch + l.reflectionGap : 0),
    ),
  );
}

class TextLayerPainter extends CustomPainter {
  final Layer l;
  final TextBox box;
  TextLayerPainter(this.l, this.box) : super(repaint: textureTick);

  @override
  void paint(Canvas c, Size s) {
    final sh = box.shape, o = box.origin, cs = sh.size;
    final content = o & cs;
    final all = Offset.zero & s;
    Paint solid(Color col) => Paint()..color = col;

    if (l.bgColor != null) {
      c.drawRRect(RRect.fromRectAndRadius(content.inflate(l.bgPadding), Radius.circular(l.bgRadius)), solid(l.bgColor!));
    }
    // 3D ground shadow: the glyphs squashed and leaned back from the baseline.
    if (l.floorShadow > 0) {
      c.save();
      c.translate(o.dx, o.dy + cs.height);
      c.transform(
        (Matrix4.identity()
              ..setEntry(0, 1, -l.floorSkew)
              ..setEntry(1, 1, .5))
            .storage,
      );
      sh.draw(
        c,
        solid(l.floorColor.withValues(alpha: l.floorShadow))..maskFilter = MaskFilter.blur(BlurStyle.normal, l.fontSize * .03),
        Offset(0, -cs.height),
      );
      c.restore();
    }
    if (l.shadowBlur > 0 || l.shadowDx != 0 || l.shadowDy != 0) {
      final p = solid(l.shadowColor);
      if (l.shadowBlur > 0) p.maskFilter = MaskFilter.blur(BlurStyle.normal, l.shadowBlur / 2);
      if (l.strokeWidth > 0) {
        p
          ..style = PaintingStyle.stroke
          ..strokeWidth = l.strokeWidth * 2
          ..strokeJoin = StrokeJoin.round;
        sh.draw(c, p, o + Offset(l.shadowDx, l.shadowDy));
        p.style = PaintingStyle.fill;
      }
      sh.draw(c, p, o + Offset(l.shadowDx, l.shadowDy));
    }
    if (l.reflection > 0) {
      final top = o.dy + cs.height + l.reflectionGap;
      final r = Rect.fromLTWH(0, top, s.width, cs.height);
      c.saveLayer(r, Paint());
      c.save();
      // Mirror about the line halfway into the gap under the text.
      c.translate(0, 2 * (o.dy + cs.height) + l.reflectionGap);
      c.scale(1, -1);
      _fill(c, all);
      c.restore();
      c.drawRect(
        r,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: l.reflection),
              Colors.transparent,
            ],
          ).createShader(r),
      );
      c.restore();
    }
    if (l.depth > 0) {
      final a = l.depthAngle * math.pi / 180;
      final dir = Offset(math.cos(a), math.sin(a));
      final steps = l.depth.round();
      for (var i = steps; i >= 1; i--) {
        final p = solid(Color.lerp(l.depthColor, Colors.black, .35 * i / steps)!);
        if (l.strokeWidth > 0) {
          sh.draw(
            c,
            Paint()
              ..color = p.color
              ..style = PaintingStyle.stroke
              ..strokeWidth = l.strokeWidth * 2
              ..strokeJoin = StrokeJoin.round,
            o + dir * i.toDouble(),
          );
        }
        sh.draw(c, p, o + dir * i.toDouble());
      }
    }
    if (l.strokeWidth > 0) {
      sh.draw(
        c,
        Paint()
          ..color = l.strokeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = l.strokeWidth * 2
          ..strokeJoin = StrokeJoin.round,
        o,
      );
    }
    _fill(c, all);
    if (l.innerBlur > 0 || l.innerDx != 0 || l.innerDy != 0) {
      _inner(c, all, l.innerColor, Offset(l.innerDx, l.innerDy), l.innerBlur);
    }
    if (l.emboss > 0) {
      final k = l.fontSize * .035;
      _inner(c, all, Colors.white.withValues(alpha: l.emboss), Offset(k, k), k);
      _inner(c, all, Colors.black.withValues(alpha: l.emboss), Offset(-k, -k), k);
    }
  }

  void _fill(Canvas c, Rect all) {
    final sh = box.shape, o = box.origin;
    final tex = texture(l.textureId);
    if (tex == null && l.gradientEnd == null) {
      sh.draw(c, Paint()..color = l.color, o);
      return;
    }
    final content = o & sh.size;
    c.saveLayer(all, Paint());
    sh.draw(c, Paint()..color = Colors.white, o);
    c.drawRect(
      all,
      Paint()
        ..blendMode = BlendMode.srcIn
        ..shader = tex != null
            ? coverShader(tex, content)
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [l.color, l.gradientEnd!],
              ).createShader(content),
    );
    c.restore();
  }

  /// Shadow inside the glyphs: color everywhere inside, minus an offset blurred copy.
  void _inner(Canvas c, Rect all, Color color, Offset off, double blur) {
    final sh = box.shape, o = box.origin;
    c.saveLayer(all, Paint());
    sh.draw(c, Paint()..color = Colors.white, o);
    c.saveLayer(all, Paint()..blendMode = BlendMode.srcIn);
    c.drawRect(all, Paint()..color = color);
    final cut = Paint()
      ..color = Colors.black
      ..blendMode = BlendMode.dstOut;
    if (blur > 0) cut.maskFilter = MaskFilter.blur(BlurStyle.normal, blur / 2);
    sh.draw(c, cut, o + off);
    c.restore();
    c.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

Widget textLayer(Layer l) {
  final box = textBox(l);
  return CustomPaint(size: box.size, painter: TextLayerPainter(l, box));
}

// ---------- Shapes ----------

Path _polygon(int n, Size s, {double start = -math.pi / 2}) {
  final p = Path();
  for (var i = 0; i < n; i++) {
    final a = start + i * 2 * math.pi / n;
    final pt = Offset(s.width / 2 + math.cos(a) * s.width / 2, s.height / 2 + math.sin(a) * s.height / 2);
    i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
  }
  return p..close();
}

bool isOpenShape(ShapeKind k) => k == ShapeKind.line || k == ShapeKind.bezier;

Path shapePath(Layer l, Size s) {
  final w = s.width, h = s.height;
  switch (l.shape) {
    case ShapeKind.rectangle:
      return Path()..addRect(Offset.zero & s);
    case ShapeKind.roundedRect:
      return Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(l.cornerRadius)));
    case ShapeKind.circle:
      return Path()..addOval(Offset.zero & s);
    case ShapeKind.triangle:
      return Path()
        ..moveTo(w / 2, 0)
        ..lineTo(w, h)
        ..lineTo(0, h)
        ..close();
    case ShapeKind.diamond:
      return _polygon(4, s);
    case ShapeKind.pentagon:
      return _polygon(5, s);
    case ShapeKind.hexagon:
      return _polygon(6, s, start: 0);
    case ShapeKind.star:
      final p = Path();
      for (var i = 0; i < 10; i++) {
        final r = i.isEven ? 0.5 : 0.2;
        final a = -math.pi / 2 + i * math.pi / 5;
        final pt = Offset(w / 2 + math.cos(a) * w * r, h / 2 + math.sin(a) * h * r * 1.05 + h * 0.04);
        i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
      }
      return p..close();
    case ShapeKind.heart:
      return Path()
        ..moveTo(w / 2, h * 0.28)
        ..cubicTo(w * 0.2, -h * 0.1, -w * 0.25, h * 0.45, w / 2, h)
        ..moveTo(w / 2, h * 0.28)
        ..cubicTo(w * 0.8, -h * 0.1, w * 1.25, h * 0.45, w / 2, h);
    case ShapeKind.line:
      return Path()
        ..moveTo(0, h / 2)
        ..lineTo(w, h / 2);
    case ShapeKind.arrow:
      return Path()
        ..moveTo(0, h * 0.35)
        ..lineTo(w * 0.65, h * 0.35)
        ..lineTo(w * 0.65, 0)
        ..lineTo(w, h / 2)
        ..lineTo(w * 0.65, h)
        ..lineTo(w * 0.65, h * 0.65)
        ..lineTo(0, h * 0.65)
        ..close();
    case ShapeKind.bezier:
      final b = l.bezier;
      return Path()
        ..moveTo(b[0] * w, b[1] * h)
        ..cubicTo(b[2] * w, b[3] * h, b[4] * w, b[5] * h, b[6] * w, b[7] * h);
  }
}

class ShapePainter extends CustomPainter {
  final Layer l;
  final bool editPoints;
  ShapePainter(this.l, {this.editPoints = false}) : super(repaint: textureTick);

  @override
  void paint(Canvas c, Size s) {
    final path = shapePath(l, s);
    final open = isOpenShape(l.shape);
    final lineW = math.max(l.strokeWidth, 2.0);
    if (l.shadowBlur > 0 || l.shadowDx != 0 || l.shadowDy != 0) {
      c.drawPath(
        path.shift(Offset(l.shadowDx, l.shadowDy)),
        Paint()
          ..color = l.shadowColor
          ..style = open || !l.fill ? PaintingStyle.stroke : PaintingStyle.fill
          ..strokeWidth = lineW
          ..strokeCap = StrokeCap.round
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, l.shadowBlur / 2 + .01),
      );
    }
    if (l.fill && !open) {
      final p = Paint()..color = l.color;
      final tex = texture(l.textureId);
      if (tex != null) {
        p.shader = coverShader(tex, Offset.zero & s);
      } else if (l.gradientEnd != null) {
        p.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [l.color, l.gradientEnd!],
        ).createShader(Offset.zero & s);
      }
      c.drawPath(path, p);
    }
    if (l.strokeWidth > 0 || !l.fill || open) {
      final p = Paint()
        ..color = (l.fill && !open) ? l.strokeColor : l.color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = lineW;
      c.drawPath(path, p);
    }
    if (editPoints && l.shape == ShapeKind.bezier) {
      final b = l.bezier;
      final pts = [for (var i = 0; i < 8; i += 2) Offset(b[i] * s.width, b[i + 1] * s.height)];
      final guide = Paint()
        ..color = Colors.cyanAccent
        ..strokeWidth = 2;
      c.drawLine(pts[0], pts[1], guide);
      c.drawLine(pts[3], pts[2], guide);
      for (final pt in pts) {
        c.drawCircle(pt, 14, Paint()..color = Colors.cyanAccent);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

// ---------- Perspective (4-corner warp) ----------

/// Projective matrix mapping the box (0,0,w,h) onto the quad given by corner offsets [p] (fractions of w/h).
Matrix4 perspectiveMatrix(List<double> p, Size s) {
  final w = s.width, h = s.height;
  final x0 = p[0] * w, y0 = p[1] * h;
  final x1 = w + p[2] * w, y1 = p[3] * h;
  final x2 = w + p[4] * w, y2 = h + p[5] * h;
  final x3 = p[6] * w, y3 = h + p[7] * h;
  final dx1 = x1 - x2, dx2 = x3 - x2, dx3 = x0 - x1 + x2 - x3;
  final dy1 = y1 - y2, dy2 = y3 - y2, dy3 = y0 - y1 + y2 - y3;
  double a, b, c, d, e, f, g = 0, hh = 0;
  if (dx3.abs() < 1e-9 && dy3.abs() < 1e-9) {
    a = x1 - x0;
    b = x2 - x1;
    c = x0;
    d = y1 - y0;
    e = y2 - y1;
    f = y0;
  } else {
    final den = dx1 * dy2 - dx2 * dy1;
    g = (dx3 * dy2 - dx2 * dy3) / den;
    hh = (dx1 * dy3 - dx3 * dy1) / den;
    a = x1 - x0 + g * x1;
    b = x3 - x0 + hh * x3;
    c = x0;
    d = y1 - y0 + g * y1;
    e = y3 - y0 + hh * y3;
    f = y0;
  }
  return Matrix4.zero()
    ..setEntry(0, 0, a / w)
    ..setEntry(0, 1, b / h)
    ..setEntry(0, 3, c)
    ..setEntry(1, 0, d / w)
    ..setEntry(1, 1, e / h)
    ..setEntry(1, 3, f)
    ..setEntry(2, 2, 1)
    ..setEntry(3, 0, g / w)
    ..setEntry(3, 1, hh / h)
    ..setEntry(3, 3, 1);
}

class Perspective extends SingleChildRenderObjectWidget {
  final List<double> corners;
  const Perspective({super.key, required this.corners, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPerspective(corners);

  @override
  void updateRenderObject(BuildContext context, _RenderPerspective r) {
    r.corners = corners;
    r.markNeedsPaint();
  }
}

class _RenderPerspective extends RenderProxyBox {
  List<double> corners;
  _RenderPerspective(this.corners);

  Matrix4 get _m => perspectiveMatrix(corners, size);

  @override
  void paint(PaintingContext context, Offset offset) => context.pushTransform(needsCompositing, offset, _m, super.paint);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => result.addWithPaintTransform(
    transform: _m,
    position: position,
    hitTest: (r, p) => super.hitTest(r, position: p),
  );

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.multiply(_m);
}

// ---------- Drawing ----------

class DrawingPainter extends CustomPainter {
  final List<Stroke> strokes;
  DrawingPainter(this.strokes);

  @override
  void paint(Canvas c, Size s) {
    c.saveLayer(Offset.zero & s, Paint());
    for (final st in strokes) {
      final p = Paint()
        ..color = st.color
        ..strokeWidth = st.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke
        ..blendMode = st.erase ? BlendMode.clear : BlendMode.srcOver;
      if (st.points.length == 1) {
        c.drawCircle(st.points.first, st.width / 2, p..style = PaintingStyle.fill);
        continue;
      }
      final path = Path()..moveTo(st.points.first.dx, st.points.first.dy);
      for (final pt in st.points.skip(1)) {
        path.lineTo(pt.dx, pt.dy);
      }
      c.drawPath(path, p);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

// ---------- Color matrices ----------

typedef Mat = List<double>; // 4x5 row-major, offsets in 0..255

const Mat identity = [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];

Mat mul(Mat a, Mat b) {
  // (a ∘ b): apply b first, then a.
  final r = List<double>.filled(20, 0);
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 5; j++) {
      var v = j == 4 ? a[i * 5 + 4] : 0.0;
      for (var k = 0; k < 4; k++) {
        v += a[i * 5 + k] * b[k * 5 + j];
      }
      r[i * 5 + j] = v;
    }
  }
  return r;
}

Mat lerpMat(Mat a, Mat b, double t) => [for (var i = 0; i < 20; i++) a[i] + (b[i] - a[i]) * t];

Mat brightnessMat(double v) => [1, 0, 0, 0, v * 255, 0, 1, 0, 0, v * 255, 0, 0, 1, 0, v * 255, 0, 0, 0, 1, 0];

Mat contrastMat(double v) {
  final c = 1 + v, o = 128 * (1 - c);
  return [c, 0, 0, 0, o, 0, c, 0, 0, o, 0, 0, c, 0, o, 0, 0, 0, 1, 0];
}

Mat saturationMat(double s) {
  const r = .2126, g = .7152, b = .0722;
  return [
    r * (1 - s) + s,
    g * (1 - s),
    b * (1 - s),
    0,
    0,
    r * (1 - s),
    g * (1 - s) + s,
    b * (1 - s),
    0,
    0,
    r * (1 - s),
    g * (1 - s),
    b * (1 - s) + s,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];
}

Mat hueMat(double deg) {
  final a = deg * math.pi / 180, c = math.cos(a), s = math.sin(a);
  const lr = .213, lg = .715, lb = .072;
  return [
    lr + c * (1 - lr) + s * -lr,
    lg + c * -lg + s * -lg,
    lb + c * -lb + s * (1 - lb),
    0,
    0,
    lr + c * -lr + s * .143,
    lg + c * (1 - lg) + s * .14,
    lb + c * -lb + s * -.283,
    0,
    0,
    lr + c * -lr + s * -(1 - lr),
    lg + c * -lg + s * lg,
    lb + c * (1 - lb) + s * lb,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];
}

Mat warmthMat(double v) => [1, 0, 0, 0, v * 40, 0, 1, 0, 0, 0, 0, 0, 1, 0, -v * 40, 0, 0, 0, 1, 0];
Mat tintMat(double v) => [1, 0, 0, 0, 0, 0, 1, 0, 0, v * 40, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];

final Map<String, Mat> filterPresets = {
  'None': identity,
  'Mono': saturationMat(0),
  'Noir': mul(contrastMat(.5), saturationMat(0)),
  'Sepia': [.393, .769, .189, 0, 0, .349, .686, .168, 0, 0, .272, .534, .131, 0, 0, 0, 0, 0, 1, 0],
  'Vintage': [.6, .3, .1, 0, 30, .2, .7, .1, 0, 15, .2, .1, .5, 0, 10, 0, 0, 0, 1, 0],
  'Warm': mul(warmthMat(1), saturationMat(1.15)),
  'Cool': mul(warmthMat(-1), saturationMat(1.05)),
  'Vivid': mul(contrastMat(.2), saturationMat(1.6)),
  'Fade': mul(brightnessMat(.08), mul(contrastMat(-.25), saturationMat(.7))),
  'Dramatic': mul(contrastMat(.45), saturationMat(.75)),
  'Polaroid': [1.438, -.062, -.062, 0, 0, -.122, 1.378, -.122, 0, 0, -.016, -.016, 1.483, 0, 0, 0, 0, 0, 1, 0],
  'Kodak': [1.13, -.4, .35, 0, 18, -.26, 1.1, .3, 0, -4, .05, -.12, .9, 0, 12, 0, 0, 0, 1, 0],
  'Techni': [1.91, -.85, -.09, 0, 11, -.23, 1.6, -.33, 0, -15, -.23, -.4, 1.4, 0, -5, 0, 0, 0, 1, 0],
  'Lomo': mul(contrastMat(.35), mul(saturationMat(1.3), tintMat(.4))),
  'Sunset': mul(warmthMat(1.6), hueMat(-8)),
  'Purple': hueMat(40),
  'Emerald': hueMat(-60),
  'Invert': [-1, 0, 0, 0, 255, 0, -1, 0, 0, 255, 0, 0, -1, 0, 255, 0, 0, 0, 1, 0],
};

Mat adjustMat(Adjust a) {
  var m = lerpMat(identity, filterPresets[a.filter] ?? identity, a.filterStrength);
  m = mul(brightnessMat(a.brightness * .5), m);
  m = mul(contrastMat(a.contrast), m);
  m = mul(saturationMat(1 + a.saturation), m);
  m = mul(hueMat(a.hue), m);
  m = mul(warmthMat(a.warmth), m);
  m = mul(tintMat(a.tint), m);
  return m;
}

// ---------- Canvas ----------

Matrix4 layerMatrix(Layer l) => Matrix4.identity()
  ..setEntry(3, 2, 0.0015)
  ..rotateZ(l.rotation)
  ..rotateX(l.rotX * math.pi / 180)
  ..rotateY(l.rotY * math.pi / 180)
  ..multiply(Matrix4.diagonal3Values(l.scale * (l.flipX ? -1 : 1), l.scale * (l.flipY ? -1 : 1), 1));

/// Keys to measure each layer's on-canvas size (for alignment tools).
final Map<String, GlobalKey> layerKeys = {};

Widget _brokenImage(BuildContext _, Object _, StackTrace? _) => const Icon(Icons.broken_image, size: 100);

Widget layerContent(Layer l, {bool editPoints = false}) {
  switch (l.kind) {
    case LayerKind.text:
      return textLayer(l);
    case LayerKind.shape:
      return CustomPaint(
        size: Size(l.width, l.height),
        painter: ShapePainter(l, editPoints: editPoints),
      );
    case LayerKind.image:
      final bytes = imageStore[l.imageId];
      if (bytes == null) return const SizedBox(width: 10, height: 10);
      Widget im = Image.memory(
        bytes,
        width: l.imageWidth,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        errorBuilder: _brokenImage,
      );
      if (l.imageFilter != 'None') {
        im = ColorFiltered(colorFilter: ColorFilter.matrix(filterPresets[l.imageFilter] ?? identity), child: im);
      }
      return l.imageRadius > 0 ? ClipRRect(borderRadius: BorderRadius.circular(l.imageRadius), child: im) : im;
    case LayerKind.drawing:
      return const SizedBox();
  }
}

class NoisePainter extends CustomPainter {
  final double amount;
  NoisePainter(this.amount);

  @override
  void paint(Canvas c, Size s) {
    final rnd = math.Random(7);
    final n = (s.width * s.height / 40 * amount).round();
    final light = <Offset>[], dark = <Offset>[];
    for (var i = 0; i < n; i++) {
      (i.isEven ? light : dark).add(Offset(rnd.nextDouble() * s.width, rnd.nextDouble() * s.height));
    }
    final w = math.max(1.5, s.shortestSide / 500);
    c.drawPoints(
      ui.PointMode.points,
      light,
      Paint()
        ..color = Colors.white.withValues(alpha: .5)
        ..strokeWidth = w,
    );
    c.drawPoints(
      ui.PointMode.points,
      dark,
      Paint()
        ..color = Colors.black.withValues(alpha: .5)
        ..strokeWidth = w,
    );
  }

  @override
  bool shouldRepaint(covariant NoisePainter old) => old.amount != amount;
}

class StripesPainter extends CustomPainter {
  final double opacity, spacing;
  StripesPainter(this.opacity, this.spacing);

  @override
  void paint(Canvas c, Size s) {
    final p = Paint()
      ..color = Colors.black.withValues(alpha: opacity)
      ..strokeWidth = spacing / 2.5;
    for (var x = -s.height; x < s.width; x += spacing) {
      c.drawLine(Offset(x, s.height), Offset(x + s.height, 0), p);
    }
  }

  @override
  bool shouldRepaint(covariant StripesPainter old) => old.opacity != opacity || old.spacing != spacing;
}

Widget background(Doc d) {
  Widget bg = Container(
    decoration: BoxDecoration(
      color: d.bgGradientEnd == null ? d.bgColor : null,
      gradient: d.bgGradientEnd == null
          ? null
          : LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [d.bgColor, d.bgGradientEnd!]),
    ),
  );
  final bytes = imageStore[d.bgImageId];
  final hasImage = bytes != null;
  Widget layer = bg;
  if (hasImage) {
    Widget photo(BoxFit fit) => Image.memory(
      bytes,
      fit: fit,
      width: d.width,
      height: d.height,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: _brokenImage,
    );
    final sigma = math.min(d.width, d.height) / 30;
    Widget img = switch (d.bgFit) {
      BgFit.fill => photo(BoxFit.cover),
      BgFit.fit => photo(BoxFit.contain),
      BgFit.stretch => photo(BoxFit.fill),
      BgFit.blur => Stack(
        fit: StackFit.expand,
        children: [
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp),
            child: photo(BoxFit.cover),
          ),
          photo(BoxFit.contain),
        ],
      ),
    };
    if (d.bgFlipX || d.bgFlipY) {
      img = Transform(
        alignment: Alignment.center,
        transform: Matrix4.diagonal3Values(d.bgFlipX ? -1 : 1, d.bgFlipY ? -1 : 1, 1),
        child: img,
      );
    }
    layer = Stack(fit: StackFit.expand, children: [bg, img]);
  }
  // Adjustments and filters apply to the background (photo or color).
  layer = ColorFiltered(colorFilter: ColorFilter.matrix(adjustMat(d.adjust)), child: layer);
  if (d.adjust.blur > 0) {
    layer = ImageFiltered(
      imageFilter: ui.ImageFilter.blur(sigmaX: d.adjust.blur, sigmaY: d.adjust.blur, tileMode: TileMode.clamp),
      child: layer,
    );
  }
  return ClipRect(
    child: Stack(
      fit: StackFit.expand,
      children: [
        layer,
        if (d.adjust.noise > 0) CustomPaint(painter: NoisePainter(d.adjust.noise)),
        if (d.adjust.stripes > 0) CustomPaint(painter: StripesPainter(d.adjust.stripes, d.adjust.stripeSpacing)),
        if (d.adjust.vignette > 0)
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                radius: 0.9,
                colors: [
                  Colors.transparent,
                  Colors.black.withValues(alpha: d.adjust.vignette),
                ],
                stops: const [.45, 1],
              ),
            ),
          ),
      ],
    ),
  );
}

/// The whole picture. [selectedId] draws a selection outline (null when exporting).
Widget canvasView(
  Doc d, {
  String? selectedId,
  bool editPoints = false,
  void Function(Layer)? onTap,
  void Function(Layer)? onPointerDown,
  void Function(Layer)? onDoubleTap,
  void Function(Layer, Offset local, Size size, bool start)? onPointDrag,
}) {
  return SizedBox(
    width: d.width,
    height: d.height,
    child: Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned.fill(child: background(d)),
        for (final l in d.layers)
          if (l.visible)
            if (l.kind == LayerKind.drawing)
              Positioned.fill(
                child: IgnorePointer(
                  child: Opacity(
                    opacity: l.opacity,
                    child: CustomPaint(painter: DrawingPainter(l.strokes)),
                  ),
                ),
              )
            else
              Positioned(
                left: l.x,
                top: l.y,
                child: FractionalTranslation(
                  translation: const Offset(-.5, -.5),
                  child: Transform(
                    alignment: Alignment.center,
                    transform: layerMatrix(l),
                    child: _wrapPerspective(
                      l,
                      Listener(
                        onPointerDown: onPointerDown == null ? null : (_) => onPointerDown(l),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onTap == null ? null : () => onTap(l),
                          onDoubleTap: onDoubleTap == null ? null : () => onDoubleTap(l),
                          onPanStart: editPoints && selectedId == l.id && onPointDrag != null
                              ? (e) => onPointDrag(l, e.localPosition, Size(l.width, l.height), true)
                              : null,
                          onPanUpdate: editPoints && selectedId == l.id && onPointDrag != null
                              ? (e) => onPointDrag(l, e.localPosition, Size(l.width, l.height), false)
                              : null,
                          child: Container(
                            key: layerKeys.putIfAbsent(l.id, GlobalKey.new),
                            foregroundDecoration: selectedId == l.id
                                ? BoxDecoration(
                                    border: Border.all(color: Colors.cyanAccent, width: 3 / l.scale.clamp(.2, 10)),
                                  )
                                : null,
                            child: Opacity(
                              opacity: l.opacity,
                              child: layerContent(l, editPoints: editPoints && selectedId == l.id),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
        if (d.borderWidth > 0)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: d.borderColor, width: d.borderWidth),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

Widget _wrapPerspective(Layer l, Widget child) => l.hasPerspective ? Perspective(corners: l.persp, child: child) : child;

class Checkerboard extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    const cell = 24.0;
    c.clipRect(Offset.zero & s); // the last cells are cut off at the edge
    final p = Paint()..color = const Color(0xFFCCCCCC);
    c.drawRect(Offset.zero & s, Paint()..color = Colors.white);
    for (var y = 0.0; y < s.height; y += cell) {
      for (var x = ((y / cell).round().isEven ? 0.0 : cell); x < s.width; x += cell * 2) {
        c.drawRect(Rect.fromLTWH(x, y, cell, cell), p);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

class GridPainter extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: .5)
      ..strokeWidth = math.max(1, s.shortestSide / 600);
    for (var i = 1; i < 6; i++) {
      c.drawLine(Offset(s.width * i / 6, 0), Offset(s.width * i / 6, s.height), p);
      c.drawLine(Offset(0, s.height * i / 6), Offset(s.width, s.height * i / 6), p);
    }
    final mid = Paint()
      ..color = Colors.cyanAccent.withValues(alpha: .7)
      ..strokeWidth = p.strokeWidth * 1.5;
    c.drawLine(Offset(s.width / 2, 0), Offset(s.width / 2, s.height), mid);
    c.drawLine(Offset(0, s.height / 2), Offset(s.width, s.height / 2), mid);
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}
