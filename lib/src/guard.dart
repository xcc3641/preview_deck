import 'dart:convert';
import 'dart:io';

import 'config.dart';

const _marker = 'preview_deck.bridge';

/// Where packages live: this app itself and the ones that are folders on this
/// computer. Packages from a server cannot import the app's preview code.
Map<String, String> _localPackages(String root) {
  final f = File('$root/.dart_tool/package_config.json');
  if (!f.existsSync()) throw const DeckError('Run `flutter pub get` first.');
  return {
    for (final p in (jsonDecode(f.readAsStringSync()) as Map)['packages'] as List)
      if (!'${(p as Map)['rootUri']}'.contains(':'))
        '${p['name']}': _rootOf(p, f).resolve('${p['packageUri'] ?? 'lib/'}').toFilePath(),
  };
}

Uri _rootOf(Map<Object?, Object?> package, File config) {
  final uri = '${package['rootUri']}';
  return config.parent.uri.resolve(uri.endsWith('/') ? uri : '$uri/');
}

/// Files reachable from [entry] by import, export and part, with who pulled each
/// in. Files are absolute paths, packages from elsewhere stay `package:` names.
Map<String, String?> reachable(String entry, Map<String, String> packages) {
  final from = <String, String?>{entry: null}, todo = [entry];
  final directive = RegExp(r'''(?<=^|;)\s*(?:import|export|part)\s+([^;]*);''', multiLine: true);
  while (todo.isNotEmpty) {
    final at = todo.removeLast(), f = File(at);
    if (!f.existsSync()) continue;
    for (final d in directive.allMatches(f.readAsStringSync())) {
      // Every quoted name, so both sides of a conditional import count.
      for (final q in RegExp(r'''['"]([^'"]+)['"]''').allMatches(d[1]!)) {
        final uri = Uri.parse(q[1]!), here = packages[uri.pathSegments.firstOrNull];
        final path = switch (uri.scheme) {
          'package' when here != null => Uri.file(
            here,
          ).resolve(uri.pathSegments.skip(1).join('/')).toFilePath(),
          '' => Uri.file(at).resolveUri(uri).toFilePath(),
          _ => '$uri',
        };
        if (from.containsKey(path)) continue;
        from[path] = at;
        if (uri.scheme == '' || here != null) todo.add(path);
      }
    }
  }
  return from;
}

/// Passes, or throws with the chain of imports that lets preview code in.
/// [what] holds entries (`.dart`, else `lib/main.dart`) and folders with a finished build.
String checkRelease(ProjectConfig p, [List<String> what = const []]) {
  final entries = what.where((w) => w.endsWith('.dart')).toList(), lines = <String>[];
  final packages = _localPackages(p.root);
  String full(String path) => Uri.directory(p.root).resolve(path).toFilePath();
  String short(String path) => path.startsWith('${p.root}/') ? path.substring(p.root.length + 1) : path;
  final own = packages.remove('preview_deck');
  final preview = {full(p.entry), if (p.bridge case final b?) full(b)};
  for (final entry in entries.isEmpty ? const ['lib/main.dart'] : entries) {
    if (!File(full(entry)).existsSync()) {
      throw DeckError('There is no $entry. Name the entry you release: `pdeck check lib/main_prod.dart`.');
    }
    final all = reachable(full(entry), packages);
    for (final f in all.keys) {
      final bad =
          preview.contains(f) || f.startsWith('package:preview_deck/') || (own != null && f.startsWith(own));
      if (!bad) continue;
      final chain = [short(f)];
      for (var at = all[f]; at != null; at = all[at]) {
        chain.add(short(at));
      }
      throw DeckError('Preview code would ship: ${chain.reversed.join(' -> ')}');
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
    final packages = File('${p.root}/.dart_tool/package_config.json');
    if (!packages.existsSync()) return null;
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
  if (staleBridge(p, original) == null) return '${p.bridge} is up to date.';
  File('${p.root}/${p.bridge}')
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
  final main = File('$dir/lib/main.dart');
  final app = main.existsSync()
      ? RegExp(r'runApp\(\s*(?:const\s+)?([A-Z]\w*)\(\s*\)').firstMatch(main.readAsStringSync())?.group(1)
      : null;
  File('$dir/$entry')
    ..createSync(recursive: true)
    ..writeAsStringSync('''
import 'package:flutter/widgets.dart';
${depends ? "// Only this entry uses it, so it stays a dev dependency.\n// ignore: depend_on_referenced_packages\nimport 'package:preview_deck/preview_deck.dart';" : "import 'web_preview/preview_deck.dart';"}

import 'main.dart' as app;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  PreviewDeck(
    ${app == null ? '// TODO: what main.dart gives to runApp.\n    ' : ''}app: () => const app.${app ?? 'MyApp'}(),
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
