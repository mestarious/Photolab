import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'render.dart';

/// Decodes [bytes], downsizes so the longest side is at most [maxSide], returns image bytes + size.
Future<(Uint8List, Size)> loadScaled(Uint8List bytes, {int maxSide = 2048}) async {
  var scaled = false;
  // One decode straight to the target size: a full-size decode of a big photo can run a phone out of memory.
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(bytes),
    getTargetSize: (w, h) {
      scaled = w > maxSide || h > maxSide;
      if (!scaled) return const ui.TargetImageSize();
      return w >= h ? ui.TargetImageSize(width: maxSide) : ui.TargetImageSize(height: maxSide);
    },
  );
  final im = (await codec.getNextFrame()).image;
  codec.dispose();
  final size = Size(im.width.toDouble(), im.height.toDouble());
  // Crop and Remove BG can't read every format the phone can (HEIC), so anything but JPEG/PNG is converted.
  final editable = bytes.length > 1 && ((bytes[0] == 0xFF && bytes[1] == 0xD8) || (bytes[0] == 0x89 && bytes[1] == 0x50));
  if (!scaled && editable) {
    im.dispose();
    return (bytes, size);
  }
  final data = await im.toByteData(format: ui.ImageByteFormat.png);
  im.dispose();
  return (data!.buffer.asUint8List(), size);
}

Future<Size> imageSize(Uint8List bytes) async {
  final im = await decodeImageFromList(bytes);
  final s = Size(im.width.toDouble(), im.height.toDouble());
  im.dispose();
  return s;
}

Future<Directory> _dir(String name) async {
  final d = Directory('${(await getApplicationDocumentsDirectory()).path}/$name');
  if (!d.existsSync()) d.createSync(recursive: true);
  return d;
}

// ---------- Projects ----------

class ProjectInfo {
  final String id;
  final File thumb;
  final DateTime modified;
  ProjectInfo(this.id, this.thumb, this.modified);
}

void _replaceFile(String path, String text) {
  File('$path.tmp')
    ..writeAsStringSync(text, flush: true)
    ..renameSync(path);
}

/// Images first, then project.json swapped in, then unused images dropped:
/// being killed halfway never loses the previous copy.
void _writeDir(Directory dir, Doc doc) {
  final keep = doc.imageIds;
  for (final id in keep) {
    final b = imageStore[id];
    final f = File('${dir.path}/img_$id');
    if (b != null && (!f.existsSync() || f.lengthSync() != b.length)) f.writeAsBytesSync(b);
  }
  _replaceFile('${dir.path}/project.json', jsonEncode(doc.toJson()));
  for (final f in dir.listSync().whereType<File>()) {
    final n = f.uri.pathSegments.last;
    if (n.startsWith('img_') && !keep.contains(n.substring(4))) f.deleteSync();
  }
}

Future<String> saveProject(Doc doc, Uint8List? thumbPng, {String? id}) async {
  id ??= newId();
  final dir = Directory('${(await _dir('projects')).path}/$id')..createSync(recursive: true);
  _writeDir(dir, doc);
  if (thumbPng != null) File('${dir.path}/thumb.png').writeAsBytesSync(thumbPng);
  return id;
}

Future<List<ProjectInfo>> listProjects() async {
  final root = await _dir('projects');
  final list = <ProjectInfo>[];
  for (final d in root.listSync().whereType<Directory>()) {
    final json = File('${d.path}/project.json');
    if (!json.existsSync()) continue;
    list.add(
      ProjectInfo(d.uri.pathSegments.where((s) => s.isNotEmpty).last, File('${d.path}/thumb.png'), json.lastModifiedSync()),
    );
  }
  list.sort((a, b) => b.modified.compareTo(a.modified));
  return list;
}

Future<Doc> loadProject(String id) async => _loadDir(Directory('${(await _dir('projects')).path}/$id'));

Doc _loadDir(Directory dir) {
  for (final f in dir.listSync().whereType<File>()) {
    final name = f.uri.pathSegments.last;
    if (name.startsWith('img_')) imageStore[name.substring(4)] = f.readAsBytesSync();
  }
  return Doc.fromJson(jsonDecode(File('${dir.path}/project.json').readAsStringSync()));
}

Future<void> deleteProject(String id) async {
  final dir = Directory('${(await _dir('projects')).path}/$id');
  if (dir.existsSync()) dir.deleteSync(recursive: true);
}

Future<void> duplicateProject(String id) async {
  final root = (await _dir('projects')).path;
  final to = Directory('$root/${newId()}')..createSync();
  for (final f in Directory('$root/$id').listSync().whereType<File>()) {
    f.copySync('${to.path}/${f.uri.pathSegments.last}');
  }
}

// ---------- Custom fonts ----------

/// Same name at import and at startup, or projects lose their font after a restart.
String _fontFamily(String fileName) => fileName.split('.').first.replaceAll(RegExp(r'[^A-Za-z0-9_ -]'), '');

Future<void> _register(String family, Uint8List bytes) async {
  final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
  customFonts.add(family);
}

Future<void> loadCustomFonts() async {
  for (final f in (await _dir('fonts')).listSync().whereType<File>()) {
    try {
      await _register(_fontFamily(f.uri.pathSegments.last), f.readAsBytesSync());
    } catch (_) {}
  }
}

Future<String> importFont(String fileName, Uint8List bytes) async {
  var family = _fontFamily(fileName);
  if (family.isEmpty) family = 'Font ${newId()}'; // file name without any latin letters
  await _register(family, bytes);
  File('${(await _dir('fonts')).path}/$family.${fileName.split('.').last}').writeAsBytesSync(bytes);
  return family;
}

// ---------- Export ----------

Future<File> writeTemp(Uint8List bytes, String ext) async {
  final f = File('${(await getTemporaryDirectory()).path}/photolab_${newId()}.$ext');
  await f.writeAsBytes(bytes);
  return f;
}

Future<Uint8List> pngToJpgAsync(Uint8List png, int quality) => Isolate.run(() => pngToJpg(png, quality));

/// JPEG has no transparency, so flatten onto white first.
Uint8List pngToJpg(Uint8List png, int quality) {
  final src = img.decodePng(png)!;
  final out = img.Image(width: src.width, height: src.height)..clear(img.ColorRgb8(255, 255, 255));
  img.compositeImage(out, src);
  return img.encodeJpg(out, quality: quality);
}

// ---------- Autosave ----------

Future<void> autosave(Doc doc) async {
  try {
    _writeDir(await _dir('autosave'), doc);
  } catch (e) {
    debugPrint('Autosave failed: $e'); // runs unattended; an explicit save reports its own errors
  }
}

Future<Doc?> recoverAutosave() async {
  final dir = await _dir('autosave');
  if (!File('${dir.path}/project.json').existsSync()) return null;
  return _loadDir(dir);
}

// ---------- Portable project file (.plab = JSON with embedded images) ----------

Uint8List exportProjectFile(Doc doc) => utf8.encode(
  jsonEncode({
    'format': 'photolab',
    'version': 1,
    'doc': doc.toJson(),
    'images': {
      for (final id in doc.imageIds)
        if (imageStore[id] != null) id: base64Encode(imageStore[id]!),
    },
  }),
);

Doc importProjectFile(Uint8List bytes) {
  final j = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  if (j['format'] != 'photolab') throw const FormatException('Not a Photolab project file');
  final doc = Doc.fromJson(j['doc']);
  // The file can come from anyone: ids become file names, and the size becomes a GPU texture.
  if (doc.imageIds.any((id) => !RegExp(r'^\w+$').hasMatch(id)) ||
      !(doc.width >= 1 && doc.height >= 1 && doc.width <= maxCanvasSide && doc.height <= maxCanvasSide)) {
    throw const FormatException('Damaged project file');
  }
  final images = j['images'] as Map<String, dynamic>;
  for (final id in doc.imageIds) {
    if (images[id] != null) imageStore[id] = base64Decode(images[id]);
  }
  return doc;
}

// ---------- Saved text styles ----------

Future<File> _stylesFile() async => File('${(await getApplicationDocumentsDirectory()).path}/styles.json');

Future<List<Map<String, dynamic>>> loadUserStyles() async {
  final f = await _stylesFile();
  if (!f.existsSync()) return [];
  try {
    return (jsonDecode(f.readAsStringSync()) as List).cast<Map<String, dynamic>>().toList();
  } catch (e) {
    debugPrint('Saved styles unreadable: $e');
    return [];
  }
}

Future<void> saveUserStyles(List<Map<String, dynamic>> styles) async =>
    _replaceFile((await _stylesFile()).path, jsonEncode(styles));
