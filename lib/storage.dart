import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'render.dart';

/// Decodes [bytes], downsizes so the longest side is at most [maxSide], returns PNG bytes + size.
Future<(Uint8List, Size)> loadScaled(Uint8List bytes, {int maxSide = 2048}) async {
  final probe = await ui.instantiateImageCodec(bytes);
  final first = (await probe.getNextFrame()).image;
  final w = first.width, h = first.height;
  first.dispose();
  final f = maxSide / (w > h ? w : h);
  if (f >= 1) {
    return (bytes, Size(w.toDouble(), h.toDouble()));
  }
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: (w * f).round(), targetHeight: (h * f).round());
  final im = (await codec.getNextFrame()).image;
  final data = await im.toByteData(format: ui.ImageByteFormat.png);
  final size = Size(im.width.toDouble(), im.height.toDouble());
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

Future<String> saveProject(Doc doc, Uint8List? thumbPng, {String? id}) async {
  id ??= newId();
  final dir = Directory('${(await _dir('projects')).path}/$id')..createSync(recursive: true);
  for (final f in dir.listSync()) {
    f.deleteSync();
  }
  for (final imgId in doc.imageIds) {
    final b = imageStore[imgId];
    if (b != null) File('${dir.path}/img_$imgId').writeAsBytesSync(b);
  }
  if (thumbPng != null) File('${dir.path}/thumb.png').writeAsBytesSync(thumbPng);
  File('${dir.path}/project.json').writeAsStringSync(jsonEncode(doc.toJson()));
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

// ---------- Custom fonts ----------

Future<void> _register(String family, Uint8List bytes) async {
  final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
  customFonts.add(family);
}

Future<void> loadCustomFonts() async {
  for (final f in (await _dir('fonts')).listSync().whereType<File>()) {
    try {
      await _register(f.uri.pathSegments.last.split('.').first, f.readAsBytesSync());
    } catch (_) {}
  }
}

Future<String> importFont(String fileName, Uint8List bytes) async {
  final family = fileName.split('.').first.replaceAll(RegExp(r'[^A-Za-z0-9_ -]'), '');
  await _register(family, bytes);
  File('${(await _dir('fonts')).path}/$fileName').writeAsBytesSync(bytes);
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
  final dir = await _dir('autosave');
  final keep = doc.imageIds;
  for (final f in dir.listSync().whereType<File>()) {
    final n = f.uri.pathSegments.last;
    if (n.startsWith('img_') && !keep.contains(n.substring(4))) f.deleteSync();
  }
  for (final id in keep) {
    final f = File('${dir.path}/img_$id');
    if (!f.existsSync() && imageStore[id] != null) f.writeAsBytesSync(imageStore[id]!);
  }
  File('${dir.path}/project.json').writeAsStringSync(jsonEncode(doc.toJson()));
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
  (j['images'] as Map<String, dynamic>).forEach((id, b64) => imageStore[id] = base64Decode(b64));
  return Doc.fromJson(j['doc']);
}

// ---------- Saved text styles ----------

Future<File> _stylesFile() async => File('${(await getApplicationDocumentsDirectory()).path}/styles.json');

Future<List<Map<String, dynamic>>> loadUserStyles() async {
  final f = await _stylesFile();
  if (!f.existsSync()) return [];
  return (jsonDecode(f.readAsStringSync()) as List).cast<Map<String, dynamic>>();
}

Future<void> saveUserStyles(List<Map<String, dynamic>> styles) async =>
    (await _stylesFile()).writeAsStringSync(jsonEncode(styles));
