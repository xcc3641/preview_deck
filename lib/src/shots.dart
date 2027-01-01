import 'dart:convert';
import 'dart:io';

import 'config.dart';
import 'devices.dart';

/// One picture to take: a page on a screen, in a language, at a text size.
class Combo {
  const Combo(this.page, this.screen, this.lang, this.text, [this.set = const {}]);
  final String page, lang;
  final Screen screen;
  final double text;
  final Map<String, String> set;

  String get key =>
      [page, screen.id, lang, number(text), for (final e in set.entries) '${e.key}=${e.value}'].join('.');

  Map<String, Object?> get params => {
    'page': page,
    'lang': lang,
    'text': text,
    'pad': screen.safe,
    'set': set,
  };

  Map<String, Object?> toJson() => {
    'page': page,
    'screen': screen.id,
    'lang': lang,
    'text': text,
    if (set.isNotEmpty) 'set': set,
  };
}

String number(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';

/// Pictures of every page, each with the one from before the current change.
class ShotStore {
  ShotStore(this.dir) {
    Directory(dir).createSync(recursive: true);
    if (_index.existsSync()) {
      final m = jsonDecode(_index.readAsStringSync()) as Map;
      _round = m['round'] as String?;
      shots = (m['shots'] as Map).map((k, v) => MapEntry(k as String, (v as Map).cast<String, Object?>()));
    }
  }

  final String dir;

  /// The commit the current round of changes started from.
  String? _round;
  Map<String, Map<String, Object?>> shots = {};

  File get _index => File('$dir/index.json');
  String path(String key, {bool before = false}) => file('$key${before ? '.before' : ''}.webp');

  /// Page ids may hold anything, such as `settings/profile`; file names may not.
  String file(String name) => '$dir/${name.replaceAll('%', '%25').replaceAll('/', '%2F')}';

  /// Files a new picture. The old one becomes "before" on the first change of
  /// a round and stays there; the next commit that changes a picture opens a new round.
  Future<void> put(
    Combo c,
    List<int> image,
    List<Object?> over,
    String commit,
    Future<bool> Function(List<int> a, List<int> b) same,
  ) async {
    final now = File(path(c.key)), before = File(path(c.key, before: true));
    final old = now.existsSync() && shots.containsKey(c.key) ? now.readAsBytesSync() : null;
    if (old != null && !await same(old, image)) {
      if (_round != commit) {
        for (final k in shots.keys) {
          _forget(k);
        }
        _round = commit;
      }
      if (!before.existsSync()) before.writeAsBytesSync(old);
    }
    _round ??= commit;
    now.writeAsBytesSync(image);
    if (before.existsSync() && await same(before.readAsBytesSync(), image)) before.deleteSync();
    shots[c.key] = {
      ...c.toJson(),
      'moves': ?shots[c.key]?['moves'],
      'at': DateTime.now().millisecondsSinceEpoch,
      if (over.isNotEmpty) 'over': over,
      if (before.existsSync()) 'before': true,
    };
  }

  /// How long one picture takes on this computer, in ms.
  int get pace {
    final all = [for (final s in shots.values) ?(s['ms'] as int?)];
    return all.isEmpty ? 2500 : all.reduce((a, b) => a + b) ~/ all.length;
  }

  /// Keeps the old picture out of sight: it would pass for a new one.
  void fail(Combo c) =>
      shots[c.key] = {...?shots[c.key], ...c.toJson(), 'at': 0, 'failed': true}..remove('over');
  bool failed(String key) => shots[key]?['failed'] == true;

  void _forget(String key) {
    final f = File(path(key, before: true));
    if (f.existsSync()) f.deleteSync();
    shots[key]!.remove('before');
  }

  void save() {
    _index.writeAsStringSync(jsonEncode({'round': _round, 'shots': shots}));
  }
}

/// Name of the commit the app is on; empty without git.
String commitOf(String root) {
  try {
    final r = Process.runSync('git', ['rev-parse', 'HEAD'], workingDirectory: root);
    return r.exitCode == 0 ? '${r.stdout}'.trim() : '';
  } on ProcessException {
    return '';
  }
}

/// When the app's code or assets last changed.
int codeTime(ProjectConfig p) {
  var t = 0;
  for (final d in ['lib', 'assets']) {
    final dir = Directory('${p.root}/$d');
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync(recursive: true, followLinks: false)) {
      if (f is File) {
        final m = f.statSync().modified.millisecondsSinceEpoch;
        if (m > t) t = m;
      }
    }
  }
  return t;
}
