import 'dart:convert';
import 'dart:io';

import 'config.dart';

const _marker = 'preview_deck.bridge';

/// The list of packages, in the app or, in a workspace, in a folder above it. One
/// that does not know this app belongs to something else.
File? _packageConfig(String root) {
  for (var d = Directory(root); ; d = d.parent) {
    final f = File('${d.path}/.dart_tool/package_config.json');
    if (f.existsSync()) {
      final all = (jsonDecode(f.readAsStringSync()) as Map)['packages'] as List;
      if (all.cast<Map<Object?, Object?>>().any((p) => _rootOf(p, f) == Uri.directory(root))) return f;
    }
    if (d.parent.path == d.path) return null;
  }
}

/// Where packages live: this app itself and the ones that are folders on this
/// computer. Empty for those from a server or the SDK, which cannot import the
/// app's preview code.
Map<String, String> _packages(String root) {
  final f = _packageConfig(root);
  if (f == null) throw const DeckError('Run `flutter pub get` first.');
  final all = jsonDecode(f.readAsStringSync()) as Map;
  final elsewhere = [
    for (final key in ['pubCache', 'flutterRoot'])
      if (all[key] case final String uri) uri.endsWith('/') ? uri : '$uri/',
  ];
  return {
    for (final p in (all['packages'] as List).cast<Map<Object?, Object?>>())
      if (_rootOf(p, f) case final at)
        '${p['name']}': elsewhere.any('$at'.startsWith) || '$at'.contains('/.pub-cache/')
            ? ''
            : at.resolve('${p['packageUri'] ?? 'lib/'}').toFilePath(),
  };
}

/// Takes out comments and texts over several lines, where an import is none.
String _plain(String code) => code.replaceAllMapped(
  RegExp(
    r"""'''[\s\S]*?'''|"{3}[\s\S]*?"{3}|'(?:\\.|[^'\\\n])*'|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/""",
  ),
  (m) => RegExp('^(\'(?!\'\')|"(?!""))').hasMatch(m[0]!) ? m[0]! : ' ',
);

Uri _rootOf(Map<Object?, Object?> package, File config) {
  final uri = '${package['rootUri']}';
  return config.parent.uri.resolve(uri.endsWith('/') ? uri : '$uri/');
}

/// Files reachable from [entry] by import, export and part, with who pulled each
/// in. Files are absolute paths, packages from elsewhere stay `package:` names.
/// Also those that are not there, and those that hold the preview's marker.
({Map<String, String?> from, List<String> missing, Set<String> marked}) reachable(
  String entry,
  Map<String, String> packages,
) {
  final from = <String, String?>{entry: null}, todo = [entry], missing = <String>[], marked = <String>{};
  final directive = RegExp(
    r'''(?<=^|;)\s*(?:import|export|part(?:\s+of)?)\s*(?=['"])([^;]*);''',
    multiLine: true,
  );
  while (todo.isNotEmpty) {
    final at = todo.removeLast(), f = File(at);
    if (!f.existsSync()) {
      missing.add(at);
      continue;
    }
    final code = f.readAsStringSync();
    if (code.contains("'$_marker'")) marked.add(at);
    for (final d in directive.allMatches(_plain(code))) {
      // Every quoted name, so both sides of a conditional import count.
      for (final q in RegExp(r'''['"]([^'"]+)['"]''').allMatches(d[1]!)) {
        final uri = Uri.parse(q[1]!);
        final package = uri.scheme == 'package' ? packages[uri.pathSegments.first] : null;
        final here = package == '' ? null : package;
        final path = switch (uri.scheme) {
          'package' when here != null => Uri.file(
            here,
          ).resolve(uri.pathSegments.skip(1).join('/')).toFilePath(),
          // A leading slash means the package's own lib folder.
          '' when q[1]!.startsWith('/') =>
            '${packages.values.firstWhere((p) => p != '' && at.startsWith(p), orElse: () => '')}${q[1]!.substring(1)}',
          '' => Uri.file(at).resolveUri(uri).toFilePath(),
          _ => '$uri',
        };
        if (from.containsKey(path)) continue;
        from[path] = at;
        if (uri.scheme == '' || here != null) todo.add(path);
        if (uri.scheme == 'package' && package == null) missing.add(path);
      }
    }
  }
  return (from: from, missing: missing, marked: marked);
}

/// Passes, or throws with the chain of imports that lets preview code in.
/// [what] holds entries (`.dart`, else `lib/main.dart`) and folders with a finished build.
String checkRelease(ProjectConfig p, [List<String> what = const []]) {
  final entries = what.where((w) => w.endsWith('.dart')).toList(), lines = <String>[];
  final packages = _packages(p.root);
  String full(String path) => Uri.directory(p.root).resolve(path).toFilePath();
  String short(String path) => path.startsWith('${p.root}/') ? path.substring(p.root.length + 1) : path;
  final own = packages.remove('preview_deck');
  final preview = {full(p.entry), if (p.bridge case final b?) full(b)};
  for (final entry in entries.isEmpty ? const ['lib/main.dart'] : entries) {
    if (!File(full(entry)).existsSync()) {
      throw DeckError('There is no $entry. Name the entry you release: `pdeck check lib/main_prod.dart`.');
    }
    final (from: all, :missing, :marked) = reachable(full(entry), packages);
    for (final f in all.keys) {
      final bad =
          preview.contains(f) ||
          marked.contains(f) ||
          f.startsWith('package:preview_deck/') ||
          (own != null && own != '' && f.startsWith(own));
      if (!bad) continue;
      final chain = [short(f)];
      for (var at = all[f]; at != null; at = all[at]) {
        chain.add(short(at));
      }
      throw DeckError('Preview code would ship: ${chain.reversed.join(' -> ')}');
    }
    // What it imports is unknown, so this is no proof.
    if (missing.firstOrNull case final f?) {
      throw DeckError(
        '${short(all[f]!)} uses ${short(f)}, which is not there. Generate or fetch it first, then check again.',
      );
    }
    lines.add('$entry reaches ${all.length} files, none of them preview code.');
  }
  for (final bundle in what.where((w) => !w.endsWith('.dart'))) {
    final dir = Directory(bundle);
    if (!dir.existsSync()) {
      throw DeckError(
        'No such folder: $bundle. Only web builds need this; preview code does not compile for other platforms.',
      );
    }
    var n = 0;
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      n++;
      if (latin1.decode(f.readAsBytesSync()).contains(_marker)) {
        throw DeckError('Preview code is inside ${f.path}');
      }
    }
    if (n == 0) throw DeckError('$bundle is empty.');
    lines.add('$n built files in $bundle, none contains preview code.');
  }
  return lines.join('\n');
}

const _header = '''
// Copied from preview_deck by `pdeck sync`. Change it there, not here.
// dart format off
// ignore_for_file: type=lint
''';

String _copyOf(String original) => '$_header${File(original).readAsStringSync()}';

/// Says so when the app side differs from the tool's, as a copy or as a package.
String? staleBridge(ProjectConfig p, String original) {
  if (p.bridge == null) {
    final packages = _packageConfig(p.root);
    if (packages == null) return null;
    final ours = ((jsonDecode(packages.readAsStringSync()) as Map)['packages'] as List)
        .cast<Map<Object?, Object?>>()
        .where((m) => m['name'] == 'preview_deck')
        .firstOrNull;
    if (ours == null) {
      return 'This app does not depend on preview_deck: `flutter pub add --dev preview_deck`.';
    }
    final f = File.fromUri(_rootOf(ours, packages).resolve('lib/preview_deck.dart'));
    return f.existsSync() && f.readAsStringSync() == File(original).readAsStringSync()
        ? null
        : 'The app and the `pdeck` command are on different versions of preview_deck. To update both: '
              '`flutter pub upgrade preview_deck` and `dart pub global activate preview_deck`.';
  }
  final copy = File('${p.root}/${p.bridge}');
  if (!copy.existsSync()) return 'Missing ${p.bridge}; run `pdeck sync`.';
  return copy.readAsStringSync() == _copyOf(original)
      ? null
      : '${p.bridge} is from another version of the tool; run `pdeck sync`.';
}

String syncBridge(ProjectConfig p, String original) {
  if (p.bridge == null) return 'This app uses the package itself; nothing to copy.';
  final to = Uri.directory(p.root).resolve(p.bridge!).toFilePath(), old = File(to);
  if (!to.startsWith('${p.root}/') || !to.endsWith('.dart')) {
    throw DeckError('`bridge: ${p.bridge}` must be a .dart file inside the app.');
  }
  if (staleBridge(p, original) == null) return '${p.bridge} is up to date.';
  if (old.existsSync() && !old.readAsStringSync().startsWith('// Copied from preview_deck')) {
    throw DeckError('${p.bridge} is not a copy of the bridge, so it was not replaced.');
  }
  old
    ..createSync(recursive: true)
    ..writeAsStringSync(_copyOf(original));
  return 'Copied ${p.bridge}.';
}

/// Writes the config and, unless there is one, an entry that runs as it is.
String initApp(String dir, String original) {
  final pubspec = File('$dir/pubspec.yaml'), config = File('$dir/$configName');
  if (!pubspec.existsSync()) throw const DeckError('No pubspec.yaml here. Run this in the app folder.');
  if (config.existsSync()) throw const DeckError('$configName is already here.');
  final depends = RegExp(r'^\s+preview_deck:', multiLine: true).hasMatch(pubspec.readAsStringSync());
  const copy = 'lib/web_preview/preview_deck.dart', entry = 'lib/main_preview.dart';
  config.writeAsStringSync('''
# What `pdeck` shows. Everything that is on gets a button and its own pictures.
entry: $entry
${depends ? '' : 'bridge: $copy # copied by `pdeck sync`, do not edit\n'}
devices:
  - iphone
  # - iphone-se
  # - ipad
  # - duo
  # - {id: pixel, name: Pixel, size: 412x915, safe: [24, 0, 24, 0]}

langs: [en] # the first one is used when none is named
text: [1] # [1, 1.5] adds large text
''');
  final said = ['Wrote $configName.'];
  if (!depends) said.add(syncBridge(ProjectConfig.load(dir), original));
  if (File('$dir/$entry').existsSync()) return [...said, 'Next: `pdeck up`.'].join('\n');
  final main = File('$dir/lib/main.dart'), code = main.existsSync() ? main.readAsStringSync() : '';
  // The one that the app uses, so that its `MaterialPageRoute` and the like are there.
  final widgets = RegExp(
    r'''^import 'package:(?:flutter|\w+_ui)/(?:material|cupertino|material_ui|cupertino_ui)\.dart';''',
    multiLine: true,
  ).firstMatch(code)?[0];
  final app = main.existsSync()
      ? RegExp(r'runApp\(\s*((?:const\s+)?)([A-Z]\w*)\(\s*\)').firstMatch(main.readAsStringSync())
      : null;
  File('$dir/$entry')
    ..createSync(recursive: true)
    ..writeAsStringSync('''
${widgets ?? "import 'package:flutter/widgets.dart';"}
${depends ? "// Only this entry uses it, so it stays a dev dependency.\n// ignore: depend_on_referenced_packages\nimport 'package:preview_deck/preview_deck.dart';" : "import 'web_preview/preview_deck.dart';"}

import 'main.dart' as app;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  PreviewDeck(
    ${app == null ? '// TODO: what main.dart gives to runApp.\n    ' : ''}app: () => ${app?[1] ?? 'const '}app.${app?[2] ?? 'MyApp'}(),
    pages: [
      DeckPage('home', 'Home', (context) {}),
      // One line for each page worth looking at:
      // DeckPage('settings', 'Settings', (context) => Navigator.pushNamed(context, '/settings')),
    ],
  ).run();
}
''');
  said.add('Wrote $entry.');
  return [
    ...said,
    app == null ? 'Next: fill in the TODO in $entry, then `pdeck up`.' : 'Next: `pdeck up`.',
  ].join('\n');
}
