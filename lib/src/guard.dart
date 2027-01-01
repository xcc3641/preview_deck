import 'dart:convert';
import 'dart:io';

import 'config.dart';

const _marker = 'preview_deck.bridge';

/// Files reachable from [entry] by import, export and part, with who pulled each in.
Map<String, String?> reachable(String root, String entry, {String? package}) {
  final from = <String, String?>{entry: null}, todo = [entry];
  final directive = RegExp(r'''^\s*(?:import|export|part)\s+([^;]*);''', multiLine: true);
  while (todo.isNotEmpty) {
    final at = todo.removeLast(), f = File('$root/$at');
    if (!f.existsSync()) continue;
    for (final d in directive.allMatches(f.readAsStringSync())) {
      // Every quoted name, so both sides of a conditional import count.
      for (final q in RegExp(r'''['"]([^'"]+)['"]''').allMatches(d[1]!)) {
        final uri = q[1]!;
        final String path;
        if (uri.startsWith('package:$package/')) {
          path = 'lib/${uri.substring('package:$package/'.length)}';
        } else if (uri.startsWith('package:') || uri.startsWith('dart:')) {
          path = uri;
        } else {
          path = Uri.parse(at).resolve(uri).path;
        }
        if (from.containsKey(path)) continue;
        from[path] = at;
        if (!path.contains(':')) todo.add(path);
      }
    }
  }
  return from;
}

/// Passes, or throws with the chain of imports that lets preview code in.
String checkRelease(ProjectConfig p, [String? bundle]) {
  final pubspec = File('${p.root}/pubspec.yaml').readAsStringSync();
  final package = RegExp(r'^name:\s*(\S+)', multiLine: true).firstMatch(pubspec)?[1];
  final all = reachable(p.root, 'lib/main.dart', package: package);
  for (final f in all.keys) {
    if (f != p.entry && f != p.bridge && !f.startsWith('package:preview_deck/')) continue;
    final chain = [f];
    for (var at = all[f]; at != null; at = all[at]) {
      chain.add(at);
    }
    throw DeckError('Preview code would ship: ${chain.reversed.join(' -> ')}');
  }
  final lines = ['lib/main.dart reaches ${all.length} files, none of them preview code.'];
  if (bundle != null) {
    final dir = Directory(bundle);
    if (!dir.existsSync()) throw DeckError('No such folder: $bundle');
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

/// Says so when the app's copy of the bridge differs from the tool's.
String? staleBridge(ProjectConfig p, String original) {
  if (p.bridge == null) return null;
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

String initApp(String dir, String original) {
  final pubspec = File('$dir/pubspec.yaml'), config = File('$dir/$configName');
  if (!pubspec.existsSync()) throw const DeckError('No pubspec.yaml here. Run this in the app folder.');
  if (config.existsSync()) throw const DeckError('$configName is already here.');
  final depends = RegExp(r'^\s+preview_deck:', multiLine: true).hasMatch(pubspec.readAsStringSync());
  const copy = 'lib/web_preview/preview_deck.dart';
  config.writeAsStringSync('''
# What `pdeck` shows. Everything that is on gets a button and its own pictures.
entry: lib/main_preview.dart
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
  return [...said, 'Next: write lib/main_preview.dart, see the README.'].join('\n');
}
