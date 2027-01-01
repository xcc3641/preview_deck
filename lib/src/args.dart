import 'config.dart';
import 'devices.dart';
import 'shots.dart';

/// A command line split into words and `--options`. Negative numbers are words.
class Args {
  Args(List<String> argv) {
    for (var i = 0; i < argv.length; i++) {
      final a = argv[i];
      if (!a.startsWith('--')) {
        words.add(a);
        continue;
      }
      final eq = a.indexOf('='), name = a.substring(2, eq < 0 ? null : eq);
      if (flags.contains(name)) {
        on.add(name);
      } else if (!options.contains(name)) {
        throw DeckError(
          'Unknown option --$name. Have: ${[...options, ...flags.where((f) => f != 'quiet')].map((o) => '--$o').join(' ')}',
        );
      } else {
        if (eq < 0 && i + 1 >= argv.length) throw DeckError('--$name needs a value');
        (values[name] ??= []).addAll((eq < 0 ? argv[++i] : a.substring(eq + 1)).split(','));
      }
    }
  }

  static const flags = {'rotate', 'full', 'quiet'};
  static const options = {'device', 'lang', 'text', 'set'};

  final words = <String>[];
  final on = <String>{};
  final values = <String, List<String>>{};

  Map<String, String> get set {
    final all = <String, String>{};
    for (final s in values['set'] ?? const <String>[]) {
      final eq = s.indexOf('=');
      if (eq < 1) throw DeckError('--set wants name=value, got "$s"');
      all[s.substring(0, eq)] = s.substring(eq + 1);
    }
    return all;
  }

  List<double> texts(List<double> usual) => [
    for (final t in values['text'] ?? usual.map(number))
      double.tryParse(t) ?? (throw DeckError('--text wants a number such as 1.5, got "$t"')),
  ];

  /// The first language unless others are named; `all` is every one the app has.
  List<String> langs(ProjectConfig p) => switch (values['lang']) {
    null => [p.langs.first],
    final l when l.contains('all') => p.langs,
    final l => [
      for (final one in l)
        p.langs.contains(one)
            ? one
            : throw DeckError('No language "$one" in $configName. Have: ${p.langs.join(', ')}'),
    ],
  };

  /// Any known device may be named, switched on in the config or not.
  List<Device> devices(ProjectConfig p) {
    final wanted = values['device'];
    if (wanted == null) return p.devices;
    if (wanted.contains('all')) return p.known;
    return [
      for (final w in wanted)
        ...switch (p.known.where((d) => d.id == w || d.group == w).toList()) {
          [] => throw DeckError('Unknown device "$w". Have: ${deviceIds(p.known)}'),
          final found => found,
        },
    ];
  }
}
