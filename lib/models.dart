import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// In-memory image bytes, referenced by id from layers so undo snapshots stay small.
final Map<String, Uint8List> imageStore = {};

int _idSeq = 0;

/// The counter keeps ids unique when several are made within one microsecond.
String newId() => '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_${(_idSeq++).toRadixString(36)}';

String putImage(Uint8List bytes) {
  final id = newId();
  imageStore[id] = bytes;
  return id;
}

int _c(Color c) => c.toARGB32();

enum LayerKind { text, shape, image, drawing }

enum ShapeKind { rectangle, roundedRect, circle, triangle, star, heart, line, arrow, bezier, hexagon, pentagon, diamond }

const maxCanvasSide = 4096.0;

bool validCanvas(double w, double h) => w >= 16 && h >= 16 && w <= maxCanvasSide && h <= maxCanvasSide;

/// Canvas size for a w:h aspect ratio: short side 1080, long side capped at [maxCanvasSide].
Size sizeForRatio(double w, double h) {
  final k = math.min(1080 / math.min(w, h), maxCanvasSide / math.max(w, h));
  return Size((w * k).roundToDouble(), (h * k).roundToDouble());
}

/// How the background photo sits on a canvas with a different aspect ratio.
enum BgFit { fill, fit, blur, stretch }

class Stroke {
  List<Offset> points;
  Color color;
  double width;
  bool erase;
  Stroke(this.points, this.color, this.width, {this.erase = false});

  Map<String, dynamic> toJson() => {
    'p': [
      for (final o in points) ...[o.dx, o.dy],
    ],
    'c': _c(color),
    'w': width,
    'e': erase,
  };

  factory Stroke.fromJson(Map<String, dynamic> j) {
    final p = (j['p'] as List).cast<num>();
    return Stroke(
      [for (var i = 0; i + 1 < p.length; i += 2) Offset(p[i].toDouble(), p[i + 1].toDouble())],
      Color(j['c']),
      (j['w'] as num).toDouble(),
      erase: j['e'] ?? false,
    );
  }
}

class Layer {
  String id;
  LayerKind kind;
  String name;
  // Transform (center position in canvas units).
  double x, y, scale, rotation, rotX, rotY, opacity;
  bool flipX, flipY, visible, locked;

  // Text
  String text;
  String font;
  double fontSize, letterSpacing, lineHeight;
  bool bold, italic, underline;
  TextAlign align;
  Color color;
  Color? gradientEnd; // fill gradient (start = color)
  Color strokeColor;
  double strokeWidth;
  Color shadowColor;
  double shadowBlur, shadowDx, shadowDy;
  Color depthColor;
  double depth; // 3D extrusion length
  double depthAngle; // degrees
  Color? bgColor; // text highlight
  double bgPadding, bgRadius;

  double curve; // -100..100, curved text
  String? textureId; // image used as fill
  Color innerColor;
  double innerBlur, innerDx, innerDy; // inner shadow
  double emboss; // 0..1
  Color floorColor;
  double floorShadow, floorSkew; // 3D (ground) shadow opacity & lean
  double reflection, reflectionGap;
  List<double> persp; // corner offsets as fractions: tl.x,tl.y,tr.x,tr.y,br.x,br.y,bl.x,bl.y

  // Shape
  ShapeKind shape;
  List<double> bezier; // 4 control points (fractions of the box)
  double width, height, cornerRadius;
  bool fill;

  // Image
  String? imageId;
  double imageWidth, imageRadius;
  String imageFilter;

  // Drawing
  List<Stroke> strokes;

  Layer({
    required this.kind,
    String? id,
    this.name = '',
    this.x = 0,
    this.y = 0,
    this.scale = 1,
    this.rotation = 0,
    this.rotX = 0,
    this.rotY = 0,
    this.opacity = 1,
    this.flipX = false,
    this.flipY = false,
    this.visible = true,
    this.locked = false,
    this.text = '',
    this.font = 'Roboto',
    this.fontSize = 100,
    this.letterSpacing = 0,
    this.lineHeight = 1.2,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.align = TextAlign.center,
    this.color = const Color(0xFFFFFFFF),
    this.gradientEnd,
    this.strokeColor = const Color(0xFF000000),
    this.strokeWidth = 0,
    this.shadowColor = const Color(0x99000000),
    this.shadowBlur = 0,
    this.shadowDx = 0,
    this.shadowDy = 0,
    this.depthColor = const Color(0xFF555555),
    this.depth = 0,
    this.depthAngle = 45,
    this.bgColor,
    this.bgPadding = 10,
    this.bgRadius = 8,
    this.curve = 0,
    this.textureId,
    this.innerColor = const Color(0xAA000000),
    this.innerBlur = 0,
    this.innerDx = 0,
    this.innerDy = 0,
    this.emboss = 0,
    this.floorColor = const Color(0xFF000000),
    this.floorShadow = 0,
    this.floorSkew = 0.5,
    this.reflection = 0,
    this.reflectionGap = 0,
    List<double>? persp,
    List<double>? bezier,
    this.shape = ShapeKind.rectangle,
    this.width = 300,
    this.height = 300,
    this.cornerRadius = 30,
    this.fill = true,
    this.imageId,
    this.imageWidth = 500,
    this.imageRadius = 0,
    this.imageFilter = 'None',
    List<Stroke>? strokes,
  }) : id = id ?? newId(),
       strokes = strokes ?? [],
       persp = persp ?? List.filled(8, 0.0),
       bezier = bezier ?? [0, 1, .3, 0, .7, 1, 1, 0];

  bool get hasPerspective => persp.any((v) => v != 0);

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.index,
    'name': name,
    'x': x,
    'y': y,
    'scale': scale,
    'rotation': rotation,
    'rotX': rotX,
    'rotY': rotY,
    'opacity': opacity,
    'flipX': flipX,
    'flipY': flipY,
    'visible': visible,
    'locked': locked,
    'text': text,
    'font': font,
    'fontSize': fontSize,
    'letterSpacing': letterSpacing,
    'lineHeight': lineHeight,
    'bold': bold,
    'italic': italic,
    'underline': underline,
    'align': align.index,
    'color': _c(color),
    'gradientEnd': gradientEnd == null ? null : _c(gradientEnd!),
    'strokeColor': _c(strokeColor),
    'strokeWidth': strokeWidth,
    'shadowColor': _c(shadowColor),
    'shadowBlur': shadowBlur,
    'shadowDx': shadowDx,
    'shadowDy': shadowDy,
    'depthColor': _c(depthColor),
    'depth': depth,
    'depthAngle': depthAngle,
    'bgColor': bgColor == null ? null : _c(bgColor!),
    'bgPadding': bgPadding,
    'bgRadius': bgRadius,
    'curve': curve,
    'textureId': textureId,
    'innerColor': _c(innerColor),
    'innerBlur': innerBlur,
    'innerDx': innerDx,
    'innerDy': innerDy,
    'emboss': emboss,
    'floorColor': _c(floorColor),
    'floorShadow': floorShadow,
    'floorSkew': floorSkew,
    'reflection': reflection,
    'reflectionGap': reflectionGap,
    'persp': persp,
    'bezier': bezier,
    'shape': shape.index,
    'width': width,
    'height': height,
    'cornerRadius': cornerRadius,
    'fill': fill,
    'imageId': imageId,
    'imageWidth': imageWidth,
    'imageRadius': imageRadius,
    'imageFilter': imageFilter,
    'strokes': [for (final s in strokes) s.toJson()],
  };

  factory Layer.fromJson(Map<String, dynamic> j) {
    double d(String k, [double def = 0]) => (j[k] as num?)?.toDouble() ?? def;
    Color? oc(String k) => j[k] == null ? null : Color(j[k]);
    List<double>? dl(String k) => (j[k] as List?)?.map((e) => (e as num).toDouble()).toList();
    return Layer(
      curve: d('curve'),
      textureId: j['textureId'],
      innerColor: oc('innerColor') ?? const Color(0xAA000000),
      innerBlur: d('innerBlur'),
      innerDx: d('innerDx'),
      innerDy: d('innerDy'),
      emboss: d('emboss'),
      floorColor: oc('floorColor') ?? const Color(0xFF000000),
      floorShadow: d('floorShadow'),
      floorSkew: d('floorSkew', .5),
      reflection: d('reflection'),
      reflectionGap: d('reflectionGap'),
      persp: dl('persp'),
      bezier: dl('bezier'),
      id: j['id'],
      kind: LayerKind.values[j['kind']],
      name: j['name'],
      x: d('x'),
      y: d('y'),
      scale: d('scale'),
      rotation: d('rotation'),
      rotX: d('rotX'),
      rotY: d('rotY'),
      opacity: d('opacity'),
      flipX: j['flipX'],
      flipY: j['flipY'],
      visible: j['visible'],
      locked: j['locked'],
      text: j['text'],
      font: j['font'],
      fontSize: d('fontSize'),
      letterSpacing: d('letterSpacing'),
      lineHeight: d('lineHeight'),
      bold: j['bold'],
      italic: j['italic'],
      underline: j['underline'],
      align: TextAlign.values[j['align']],
      color: Color(j['color']),
      gradientEnd: oc('gradientEnd'),
      strokeColor: Color(j['strokeColor']),
      strokeWidth: d('strokeWidth'),
      shadowColor: Color(j['shadowColor']),
      shadowBlur: d('shadowBlur'),
      shadowDx: d('shadowDx'),
      shadowDy: d('shadowDy'),
      depthColor: Color(j['depthColor']),
      depth: d('depth'),
      depthAngle: d('depthAngle'),
      bgColor: oc('bgColor'),
      bgPadding: d('bgPadding'),
      bgRadius: d('bgRadius'),
      shape: ShapeKind.values[j['shape']],
      width: d('width'),
      height: d('height'),
      cornerRadius: d('cornerRadius'),
      fill: j['fill'],
      imageId: j['imageId'],
      imageWidth: d('imageWidth'),
      imageRadius: d('imageRadius'),
      imageFilter: j['imageFilter'] ?? 'None',
      strokes: [for (final s in j['strokes']) Stroke.fromJson(s)],
    );
  }

  Layer copy() => Layer.fromJson(toJson())..id = newId();
}

/// Image adjustments applied to the background photo.
class Adjust {
  double brightness = 0, contrast = 0, saturation = 0, hue = 0, warmth = 0, tint = 0;
  double blur = 0, vignette = 0, noise = 0, stripes = 0, stripeSpacing = 20;
  String filter = 'None';
  double filterStrength = 1;

  Map<String, dynamic> toJson() => {
    'brightness': brightness,
    'contrast': contrast,
    'saturation': saturation,
    'hue': hue,
    'warmth': warmth,
    'tint': tint,
    'blur': blur,
    'vignette': vignette,
    'noise': noise,
    'stripes': stripes,
    'stripeSpacing': stripeSpacing,
    'filter': filter,
    'filterStrength': filterStrength,
  };

  static Adjust fromJson(Map<String, dynamic> j) {
    double d(String k, [double def = 0]) => (j[k] as num?)?.toDouble() ?? def;
    return Adjust()
      ..brightness = d('brightness')
      ..contrast = d('contrast')
      ..saturation = d('saturation')
      ..hue = d('hue')
      ..warmth = d('warmth')
      ..tint = d('tint')
      ..blur = d('blur')
      ..vignette = d('vignette')
      ..noise = d('noise')
      ..stripes = d('stripes')
      ..stripeSpacing = d('stripeSpacing', 20)
      ..filter = j['filter']
      ..filterStrength = d('filterStrength');
  }
}

class Doc {
  double width, height;
  Color bgColor;
  Color? bgGradientEnd;
  String? bgImageId;
  bool bgFlipX = false, bgFlipY = false;
  BgFit bgFit = BgFit.fill;
  Adjust adjust = Adjust();
  Color borderColor = const Color(0xFFFFFFFF);
  double borderWidth = 0;
  List<Layer> layers = [];

  Doc(this.width, this.height, {this.bgColor = const Color(0xFFFFFFFF), this.bgGradientEnd, this.bgImageId});

  Map<String, dynamic> toJson() => {
    'width': width,
    'height': height,
    'bgColor': _c(bgColor),
    'bgGradientEnd': bgGradientEnd == null ? null : _c(bgGradientEnd!),
    'bgImageId': bgImageId,
    'bgFlipX': bgFlipX,
    'bgFlipY': bgFlipY,
    'bgFit': bgFit.index,
    'adjust': adjust.toJson(),
    'borderColor': _c(borderColor),
    'borderWidth': borderWidth,
    'layers': [for (final l in layers) l.toJson()],
  };

  factory Doc.fromJson(Map<String, dynamic> j) =>
      Doc(
          (j['width'] as num).toDouble(),
          (j['height'] as num).toDouble(),
          bgColor: Color(j['bgColor']),
          bgGradientEnd: j['bgGradientEnd'] == null ? null : Color(j['bgGradientEnd']),
          bgImageId: j['bgImageId'],
        )
        ..bgFlipX = j['bgFlipX']
        ..bgFlipY = j['bgFlipY']
        ..bgFit = BgFit.values[j['bgFit'] ?? 0]
        ..adjust = Adjust.fromJson(j['adjust'])
        ..borderColor = Color(j['borderColor'])
        ..borderWidth = (j['borderWidth'] as num).toDouble()
        ..layers = [for (final l in j['layers']) Layer.fromJson(l)];

  /// All image ids this document references (for saving projects).
  Set<String> get imageIds => {
    if (bgImageId != null) bgImageId!,
    for (final l in layers)
      if (l.imageId != null) l.imageId!,
    for (final l in layers)
      if (l.textureId != null) l.textureId!,
  };
}
