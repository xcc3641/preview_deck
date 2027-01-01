import 'dart:io';

import 'package:yaml/yaml.dart';

import 'devices.dart';

/// A problem the person or agent can act on. Shown without a stack trace.
class DeckError implements Exception {
  const DeckError(this.message);
  final String message;
  @override
  String toString() => message;
}

const configName = 'preview_deck.yaml';

/// What one app wants to see, from `preview_deck.yaml` next to its pubspec.
class ProjectConfig {
  ProjectConfig({
    required this.root,
    String? name,
    this.entry = 'lib/main_preview.dart',
    List<Device>? devices,
    this.extra = const [],
    this.langs = const ['en'],
    this.texts = const [1],
    this.bridge,
    this.port,
    this.flutterArgs = const [],
    this.clock = '2026-01-15T09:41:00',
  }) : devices = devices ?? [builtIn.first],
       name = name ?? root.split('/').last;

  final String root, entry, name;

  /// Switched on for this app: shown, and drawn by `pdeck sheet`.
  final List<Device> devices;

  /// Defined in the config, whether switched on or not.
  final List<Device> extra;
  final List<String> langs;
  final List<double> texts;

  /// A copied bridge file, for apps that do not depend on the package.
  final String? bridge;

  /// Where this app's page is, when several apps are previewed on one computer.
  final int? port;
  final List<String> flutterArgs;

  /// Pictures are taken at this moment, so a date on screen is not a change.
  final String clock;

  List<Device> get known => [...builtIn, ...extra];

  static String findRoot([String? from]) {
    for (var d = Directory(from ?? Directory.current.path).absolute; ; d = d.parent) {
      if (File('${d.path}/$configName').existsSync()) return d.resolveSymbolicLinksSync();
      if (d.parent.path == d.path) {
        throw const DeckError('No $configName here or above. In a Flutter app, `pdeck init` writes one.');
      }
    }
  }

  static ProjectConfig load(String root) => parse(File('$root/$configName').readAsStringSync(), root);

  static ProjectConfig parse(String text, String root) {
    final y = _map(text, configName);
    T? get<T>(String key, String like) => _get(y, key, like, configName);
    final on = <Device>[], extra = <Device>[];
    final args = [
      for (final a in get<List<Object?>>('flutter_args', '[--dart-define=A=b]') ?? const []) '$a',
    ];
    // Flutter takes everything after it for the app, our own arguments too.
    if (args.contains('--')) throw const DeckError('$configName: `--` is not allowed in flutter_args.');
    final langs = [
      for (final l in get<List<Object?>>('langs', '[en, de]') ?? const ['en']) '$l',
    ];
    final texts = [
      for (final t in get<List<Object?>>('text', '[1, 1.5]') ?? const [1])
        t is num ? t.toDouble() : throw DeckError('$configName: `text` wants numbers, such as [1, 1.5]'),
    ];
    for (final item in get<List<Object?>>('devices', '[iphone]') ?? const ['iphone']) {
      if (item is Map) {
        final d = _custom(item);
        extra.add(d);
        on.add(d);
        continue;
      }
      final found = builtIn.where((d) => d.id == item || d.group == item);
      if (found.isEmpty) throw DeckError('$configName: unknown device "$item". Have: ${deviceIds(builtIn)}');
      on.addAll(found);
    }
    return ProjectConfig(
      root: root,
      name: y['name']?.toString(),
      entry: get<String>('entry', 'lib/main_preview.dart') ?? 'lib/main_preview.dart',
      devices: on.isEmpty ? null : on,
      extra: extra,
      langs: langs.isEmpty ? const ['en'] : langs,
      texts: texts.isEmpty ? const [1] : texts,
      bridge: get<String>('bridge', 'lib/web_preview/preview_deck.dart'),
      port: get<int>('port', '4420'),
      flutterArgs: args,
      clock: '${y['clock'] ?? '2026-01-15T09:41:00'}',
    );
  }

  static Device _custom(Map<Object?, Object?> m) {
    final size = '${m['size']}'.split('x').map(double.tryParse).toList();
    final id = m['id'];
    if (id is! String || size.length != 2 || size.contains(null)) {
      throw const DeckError('$configName: a device needs at least {id: pixel, size: 412x915}');
    }
    return Device(
      id,
      '${m['name'] ?? id}',
      size[0]!,
      size[1]!,
      safe: _four(m['safe']) ?? const [0, 0, 0, 0],
      turnedSafe: _four(m['turned_safe']),
      radius: _four(m['radius']) ?? const [24, 24, 24, 24],
    );
  }

  static List<double>? _four(Object? v) {
    if (v is num) return List.filled(4, v.toDouble());
    if (v is List && v.length == 4) return [for (final n in v) (n as num).toDouble()];
    return null;
  }
}

String deviceIds(Iterable<Device> all) => all.map((d) => d.id).join(', ');

/// How this computer runs things. Nothing here belongs in an app's repository.
class MachineConfig {
  const MachineConfig({
    this.chrome,
    this.flutter = 'flutter',
    this.buildGate,
    this.nice = 0,
    this.minFreeGb = 0,
    this.port = 4410,
    this.idleMinutes = 30,
    this.quitHours = 24,
  });

  /// Any Chromium-based browser; found automatically when null.
  final String? chrome;
  final String flutter;

  /// For computers that queue builds. A shell command that prints a line when
  /// it is our turn and gives the turn back when its stdin closes.
  final String? buildGate;
  final int nice;
  final double minFreeGb;
  final int port;

  /// Unused this long, the compiler and browser stop; the pictures stay.
  final int idleMinutes;

  /// Unused this long, everything stops.
  final int quitHours;

  static String get path => '${_home()}/.config/preview_deck.yaml';

  static MachineConfig load() {
    final f = File(Platform.environment['PREVIEW_DECK_CONFIG'] ?? path);
    return f.existsSync() ? parse(f.readAsStringSync()) : const MachineConfig();
  }

  static MachineConfig parse(String text) {
    final y = _map(text, path);
    T? get<T>(String key, String like) => _get(y, key, like, path);
    return MachineConfig(
      chrome: get<String>('chrome', '/path/to/chromium'),
      flutter: get<String>('flutter', 'fvm flutter') ?? 'flutter',
      buildGate: get<String>('build_gate', 'my-queue hold'),
      nice: get<int>('nice', '19') ?? 0,
      minFreeGb: (get<num>('min_free_gb', '3') ?? 0).toDouble(),
      port: get<int>('port', '4410') ?? 4410,
      idleMinutes: get<int>('idle_minutes', '30') ?? 30,
      quitHours: get<int>('quit_hours', '24') ?? 24,
    );
  }
}

Map<Object?, Object?> _map(String text, String where) {
  final Object? y;
  try {
    y = loadYaml(text);
  } on YamlException catch (e) {
    throw DeckError('$where: ${e.message}');
  }
  if (y == null) return const {};
  if (y is! Map) throw DeckError('$where: expected `key: value` lines');
  return y;
}

T? _get<T>(Map<Object?, Object?> y, String key, String like, String where) => switch (y[key]) {
  null => null,
  final T v => v,
  _ => throw DeckError('$where: `$key` should look like this: `$key: $like`'),
};

String _home() => switch (Platform.environment['HOME']) {
  null || '' => throw const DeckError('HOME is not set, so there is no place for pictures and settings.'),
  final home => home,
};

/// Pictures, logs and the running service live here, outside the app.
String cacheDir(String root) {
  var h = 0xcbf29ce484222325;
  for (final c in root.codeUnits) {
    h = (h ^ c) * 0x100000001b3;
  }
  return '${_home()}/.cache/preview_deck/${root.split('/').last}-${h.toUnsigned(32).toRadixString(16)}';
}
