import 'package:material_ui/material_ui.dart';

import 'models.dart';

const palette = [
  Color(0xFFFFFFFF),
  Color(0xFF000000),
  Color(0xFF9E9E9E),
  Color(0xFFF44336),
  Color(0xFFE91E63),
  Color(0xFF9C27B0),
  Color(0xFF673AB7),
  Color(0xFF3F51B5),
  Color(0xFF2196F3),
  Color(0xFF03A9F4),
  Color(0xFF00BCD4),
  Color(0xFF009688),
  Color(0xFF4CAF50),
  Color(0xFF8BC34A),
  Color(0xFFCDDC39),
  Color(0xFFFFEB3B),
  Color(0xFFFFC107),
  Color(0xFFFF9800),
  Color(0xFFFF5722),
  Color(0xFF795548),
  Color(0xFFFFD700),
  Color(0xFFC0C0C0),
  Color(0xFF1B263B),
  Color(0xFFFFB6C1),
];

const canvasPresets = {
  'Square 1:1': Size(1080, 1080),
  'Portrait 4:5': Size(1080, 1350),
  'Story 9:16': Size(1080, 1920),
  'Wide 16:9': Size(1920, 1080),
  'Photo 3:2': Size(1620, 1080),
  'Photo 2:3': Size(1080, 1620),
  'A4': Size(1240, 1754),
  'Cover 1200×630': Size(1200, 630),
  'Thumbnail 1280×720': Size(1280, 720),
};

/// Background effect sliders: name -> (icon, getter, min, max, setter).
final Map<String, (IconData, double Function(Adjust), double, double, void Function(Adjust, double))> effectSliders = {
  'Brightness': (Icons.brightness_6, (a) => a.brightness, -1, 1, (a, v) => a.brightness = v),
  'Contrast': (Icons.contrast, (a) => a.contrast, -1, 1, (a, v) => a.contrast = v),
  'Hue': (Icons.color_lens, (a) => a.hue, -180, 180, (a, v) => a.hue = v),
  'Saturation': (Icons.invert_colors, (a) => a.saturation, -1, 1, (a, v) => a.saturation = v),
  'Warmth': (Icons.wb_sunny, (a) => a.warmth, -1, 1, (a, v) => a.warmth = v),
  'Tint': (Icons.tonality, (a) => a.tint, -1, 1, (a, v) => a.tint = v),
  'Blur': (Icons.blur_on, (a) => a.blur, 0, 40, (a, v) => a.blur = v),
  'Vignette': (Icons.vignette, (a) => a.vignette, 0, 1, (a, v) => a.vignette = v),
  'Noise': (Icons.grain, (a) => a.noise, 0, 1, (a, v) => a.noise = v),
};

// Text style = every visual field of a text layer except content and placement.
const _notStyle = {
  'id',
  'kind',
  'name',
  'x',
  'y',
  'scale',
  'rotation',
  'text',
  'imageId',
  'imageRadius',
  'imageFilter',
  'strokes',
  'visible',
  'locked',
  'shape',
  'width',
  'height',
  'bezier',
};

Map<String, dynamic> styleOf(Layer l) => {
  for (final e in l.toJson().entries)
    if (!_notStyle.contains(e.key)) e.key: e.value,
};

void applyStyle(Layer target, Map<String, dynamic> style) {
  // Start from defaults so effects missing in [style] are switched off.
  final j = Layer(kind: LayerKind.text).toJson()
    ..addAll(style)
    ..addAll({for (final k in _notStyle) k: target.toJson()[k]});
  final t = Layer.fromJson(j);
  _assign(target, t);
}

void _assign(Layer a, Layer b) {
  a
    ..font = b.font
    ..fontSize = b.fontSize
    ..letterSpacing = b.letterSpacing
    ..lineHeight = b.lineHeight
    ..bold = b.bold
    ..italic = b.italic
    ..underline = b.underline
    ..align = b.align
    ..color = b.color
    ..gradientEnd = b.gradientEnd
    ..strokeColor = b.strokeColor
    ..strokeWidth = b.strokeWidth
    ..shadowColor = b.shadowColor
    ..shadowBlur = b.shadowBlur
    ..shadowDx = b.shadowDx
    ..shadowDy = b.shadowDy
    ..depthColor = b.depthColor
    ..depth = b.depth
    ..depthAngle = b.depthAngle
    ..bgColor = b.bgColor
    ..bgPadding = b.bgPadding
    ..bgRadius = b.bgRadius
    ..curve = b.curve
    ..textureId = b.textureId
    ..innerColor = b.innerColor
    ..innerBlur = b.innerBlur
    ..innerDx = b.innerDx
    ..innerDy = b.innerDy
    ..emboss = b.emboss
    ..floorColor = b.floorColor
    ..floorShadow = b.floorShadow
    ..floorSkew = b.floorSkew
    ..reflection = b.reflection
    ..reflectionGap = b.reflectionGap
    ..persp = b.persp
    ..opacity = b.opacity
    ..rotX = b.rotX
    ..rotY = b.rotY
    ..flipX = b.flipX
    ..flipY = b.flipY;
}

/// Built-in text styles. Font sizes here are relative to 100 and rescaled on apply.
final List<Map<String, dynamic>> builtinStyles = [
  styleOf(Layer(kind: LayerKind.text, font: 'Roboto')),
  styleOf(Layer(kind: LayerKind.text, font: 'Raleway', color: const Color(0xFFF5F5F5), letterSpacing: 4)),
  styleOf(Layer(kind: LayerKind.text, font: 'Anton', strokeWidth: 6, strokeColor: Colors.black)),
  styleOf(
    Layer(
      kind: LayerKind.text,
      font: 'Monoton',
      color: const Color(0xFFFF4FD8),
      shadowColor: const Color(0xFFFF00C8),
      shadowBlur: 40,
    ),
  ),
  styleOf(
    Layer(
      kind: LayerKind.text,
      font: 'Alfa Slab One',
      color: const Color(0xFFFFE082),
      gradientEnd: const Color(0xFFB8860B),
      depth: 14,
      depthColor: const Color(0xFF6D4C00),
    ),
  ),
  styleOf(
    Layer(
      kind: LayerKind.text,
      font: 'Righteous',
      color: const Color(0xFFFF9800),
      gradientEnd: const Color(0xFFE91E63),
      strokeWidth: 4,
      strokeColor: const Color(0xFF2A0845),
      floorShadow: .5,
    ),
  ),
  styleOf(Layer(kind: LayerKind.text, font: 'Montserrat', bold: true, reflection: .45, reflectionGap: 4)),
  styleOf(Layer(kind: LayerKind.text, font: 'Cinzel', color: const Color(0xFF9E9E9E), emboss: .7)),
  styleOf(
    Layer(
      kind: LayerKind.text,
      font: 'Bangers',
      color: const Color(0xFFFFEB3B),
      strokeWidth: 5,
      strokeColor: Colors.black,
      shadowDx: 8,
      shadowDy: 8,
      shadowColor: Colors.black,
    ),
  ),
  styleOf(Layer(kind: LayerKind.text, font: 'Lobster', color: const Color(0xFFFFFFFF), curve: 35, shadowBlur: 10)),
  styleOf(Layer(kind: LayerKind.text, font: 'Bebas Neue', color: Colors.white, floorShadow: .6, floorSkew: .8)),
  styleOf(Layer(kind: LayerKind.text, font: 'Bungee', color: const Color(0xFF4DD0E1), innerBlur: 8, innerDx: 4, innerDy: 4)),
  styleOf(
    Layer(
      kind: LayerKind.text,
      font: 'Pacifico',
      color: Colors.white,
      bgColor: const Color(0xFFE91E63),
      bgPadding: 20,
      bgRadius: 16,
    ),
  ),
  styleOf(
    Layer(
      kind: LayerKind.text,
      font: 'Press Start 2P',
      color: const Color(0xFF76FF03),
      shadowDx: 5,
      shadowDy: 5,
      shadowColor: const Color(0xFF1B5E20),
    ),
  ),
  styleOf(
    Layer(
      kind: LayerKind.text,
      font: 'Great Vibes',
      color: const Color(0xFFFFD700),
      shadowBlur: 6,
      shadowColor: Colors.black54,
    ),
  ),
];

const quotes = [
  'Well done is better than well said. — Benjamin Franklin',
  'The journey of a thousand miles begins with one step. — Lao Tzu',
  'Know thyself.',
  'It does not matter how slowly you go as long as you do not stop. — Confucius',
  'Simplicity is the ultimate sophistication.',
  'Be yourself; everyone else is already taken.',
  'This above all: to thine own self be true. — Shakespeare',
  'What we think, we become.',
  'Dream big. Work hard.',
  'Stay hungry, stay humble.',
  'Happiness depends upon ourselves. — Aristotle',
  'Go confidently in the direction of your dreams. — Thoreau',
  'The best way out is always through. — Robert Frost',
  'Do what you can, with what you have, where you are.',
  'Every moment is a fresh beginning. — T.S. Eliot',
  'Little by little, one travels far.',
  'Make it happen.',
  'Good vibes only',
  'Happy Birthday!',
  'Thank you',
];

const stickers = [
  '😀',
  '😂',
  '🥰',
  '😍',
  '😎',
  '🤩',
  '😇',
  '🥳',
  '😜',
  '🤔',
  '😴',
  '😭',
  '😡',
  '🤯',
  '❤️',
  '🧡',
  '💛',
  '💚',
  '💙',
  '💜',
  '🖤',
  '🤍',
  '💔',
  '💖',
  '✨',
  '⭐',
  '🌟',
  '💫',
  '🔥',
  '💯',
  '👍',
  '👏',
  '🙏',
  '💪',
  '✌️',
  '👌',
  '🤝',
  '👑',
  '💎',
  '🎉',
  '🎊',
  '🎁',
  '🎂',
  '🎈',
  '🌹',
  '🌸',
  '🌺',
  '🌻',
  '🍀',
  '🌈',
  '☀️',
  '🌙',
  '⚡',
  '❄️',
  '🌊',
  '🍕',
  '☕',
  '🍰',
  '🎵',
  '🎶',
  '📷',
  '🎮',
  '⚽',
  '🏆',
  '🚀',
  '✈️',
  '🏖️',
  '🐱',
  '🐶',
  '🦋',
  '➡️',
  '⬅️',
  '⬆️',
  '⬇️',
  '✅',
  '❌',
  '❗',
  '❓',
  '💬',
  '💭',
  '🔔',
  '📍',
  '🕌',
  '🌙',
];
