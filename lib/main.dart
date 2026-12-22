import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'editor.dart';
import 'models.dart';
import 'presets.dart';
import 'render.dart';
import 'storage.dart';
import 'tools.dart';

const _privacyPolicyUrl = 'https://mestarious.github.io/Catcut-Privacy-Policy/photo-editor-360/';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  loadCustomFonts().catchError((Object e) => debugPrint('Custom fonts not loaded: $e'));
  // Draw behind the status and navigation bars on every Android version, not just 15+.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
      systemNavigationBarContrastEnforced: false,
    ),
  );
  runApp(const PhotolabApp());
}

class PhotolabApp extends StatelessWidget {
  const PhotolabApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Photo Editor 360',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      colorSchemeSeed: const Color(0xFF00BCD4),
      scaffoldBackgroundColor: const Color(0xFF1A1D21),
      appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF1F2328)),
    ),
    home: const HomeScreen(),
  );
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<ProjectInfo> projects = [];

  @override
  void initState() {
    super.initState();
    _refresh();
    _lostPhoto();
  }

  Future<void> _refresh() async {
    final p = await listProjects();
    if (mounted) setState(() => projects = p);
  }

  /// Android may kill the app while the camera is open; the photo is then handed over on the next start.
  Future<void> _lostPhoto() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final f = (await ImagePicker().retrieveLostData()).file;
      if (f != null) await _openPhoto(f);
    } catch (e) {
      debugPrint('No lost photo recovered: $e');
    }
  }

  /// Runs [job] and tells the user when it fails.
  Future<void> _try(String failed, Future<void> Function() job) async {
    try {
      await job();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$failed: $e')));
    }
  }

  Future<void> _open(Doc d, {String? id}) async {
    if (!mounted) return;
    releaseImages(d.imageIds);
    // The editor's "My projects" button simply returns here, where projects are listed.
    await Navigator.push(context, MaterialPageRoute(builder: (_) => EditorScreen(d, projectId: id)));
    await _refresh();
  }

  Doc _defaultDoc(Size s) {
    final d = Doc(s.width, s.height, bgColor: const Color(0xFFB5BF84), bgGradientEnd: const Color(0xFF3E6467));
    d.layers.add(
      Layer(kind: LayerKind.text, text: 'New Text', font: 'Raleway', x: s.width / 2, y: s.height / 2, fontSize: s.width / 9),
    );
    return d;
  }

  Future<void> _newCanvas() async {
    var s = await showModalBottomSheet<Size>(
      context: context,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          const ListTile(
            title: Text('Canvas size', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          ListTile(
            leading: const Icon(Icons.aspect_ratio),
            title: const Text('Custom size or ratio…'),
            onTap: () => Navigator.pop(ctx, Size.zero),
          ),
          for (final e in canvasPresets.entries)
            ListTile(
              title: Text(e.key),
              trailing: Text('${e.value.width.round()} × ${e.value.height.round()}'),
              onTap: () => Navigator.pop(ctx, e.value),
            ),
        ],
      ),
    );
    if (s == Size.zero && mounted) s = await askSize(context);
    if (s != null) _open(_defaultDoc(s));
  }

  Future<void> _photo(ImageSource src) => _try('Could not open photo', () async {
    final f = await ImagePicker().pickImage(source: src);
    if (f != null) await _openPhoto(f);
  });

  Future<void> _openPhoto(XFile f) async {
    final (bytes, size) = await loadScaled(await f.readAsBytes());
    _open(Doc(size.width, size.height, bgImageId: putImage(bytes)));
  }

  Future<void> _openFile() => _try('Could not open', () async {
    final pf = await FilePicker.pickFile();
    if (pf != null) _open(importProjectFile(await pf.readAsBytes()));
  });

  Future<void> _recover() => _try('Could not recover', () async {
    final d = await recoverAutosave();
    if (d == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No autosave found')));
      return;
    }
    _open(d);
  });

  Future<void> _projectMenu(String id) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(leading: const Icon(Icons.copy), title: const Text('Duplicate'), onTap: () => Navigator.pop(ctx, 'copy')),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (v == 'copy') await _try('Could not duplicate', () => duplicateProject(id));
    if (v == 'delete' && mounted) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Delete project?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
          ],
        ),
      );
      if (ok == true) await _try('Could not delete', () => deleteProject(id));
    }
    await _refresh();
  }

  Widget _action(IconData i, String label, VoidCallback onTap) => Expanded(
    child: Card(
      color: const Color(0xFF262B31),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Column(
            children: [
              Icon(i, size: 32, color: Colors.cyanAccent),
              const SizedBox(height: 6),
              Text(label, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final side = math.max(12.0, (MediaQuery.sizeOf(context).width - 840) / 2);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Photo Editor 360', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'recover':
                  _recover();
                case 'open':
                  _openFile();
                case 'privacy':
                  _try(
                    'Could not open the page',
                    () => launchUrl(Uri.parse(_privacyPolicyUrl), mode: LaunchMode.externalApplication),
                  );
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'recover', child: Text('Recover autosave')),
              PopupMenuItem(value: 'open', child: Text('Open project file (.plab)')),
              PopupMenuItem(value: 'privacy', child: Text('Privacy policy')),
            ],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          // Keep clear of the gesture bar and cutouts, and cap the width on tablets.
          padding: MediaQuery.paddingOf(context) + EdgeInsets.symmetric(horizontal: side, vertical: 12),
          children: [
            Row(
              children: [
                _action(Icons.add_box_outlined, 'New canvas', _newCanvas),
                _action(Icons.photo_library_outlined, 'Edit photo', () => _photo(ImageSource.gallery)),
                _action(Icons.photo_camera_outlined, 'Camera', () => _photo(ImageSource.camera)),
              ],
            ),
            Row(
              children: [
                _action(Icons.history, 'Recover autosave', _recover),
                _action(Icons.file_open_outlined, 'Open .plab file', _openFile),
              ],
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 20, 4, 8),
              child: Text('My projects', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            if (projects.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No saved projects yet. Use the save button in the editor.', textAlign: TextAlign.center),
              ),
            GridView.count(
              crossAxisCount: 3,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              children: [
                for (final p in projects)
                  GestureDetector(
                    onTap: () => _try('Could not open project', () async => _open(await loadProject(p.id), id: p.id)),
                    onLongPress: () => _projectMenu(p.id),
                    // Image.memory, not Image.file: the file cache would show stale thumbnails after re-saving.
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        color: const Color(0xFF262B31),
                        child: p.thumb.existsSync()
                            ? Image.memory(
                                p.thumb.readAsBytesSync(),
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => const Icon(Icons.image),
                              )
                            : const Icon(Icons.image),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
