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
    final on = <Device>[], extra = <Device>[];
    for (final item in y['devices'] as List? ?? const ['iphone']) {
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
      name: y['name'] as String?,
      entry: y['entry'] as String? ?? 'lib/main_preview.dart',
      devices: on.isEmpty ? null : on,
      extra: extra,
      langs: [
        for (final l in y['langs'] as List? ?? const ['en']) '$l',
      ],
      texts: [
        for (final t in y['text'] as List? ?? const [1]) (t as num).toDouble(),
      ],
      bridge: y['bridge'] as String?,
      port: y['port'] as int?,
      flutterArgs: [for (final a in y['flutter_args'] as List? ?? const []) '$a'],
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

  static String get path => '${Platform.environment['HOME']}/.config/preview_deck.yaml';

  static MachineConfig load() {
    final f = File(Platform.environment['PREVIEW_DECK_CONFIG'] ?? path);
    return f.existsSync() ? parse(f.readAsStringSync()) : const MachineConfig();
  }

  static MachineConfig parse(String text) {
    final y = _map(text, path);
    return MachineConfig(
      chrome: y['chrome'] as String?,
      flutter: y['flutter'] as String? ?? 'flutter',
      buildGate: y['build_gate'] as String?,
      nice: y['nice'] as int? ?? 0,
      minFreeGb: (y['min_free_gb'] as num? ?? 0).toDouble(),
      port: y['port'] as int? ?? 4410,
      idleMinutes: y['idle_minutes'] as int? ?? 30,
      quitHours: y['quit_hours'] as int? ?? 24,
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

/// Pictures, logs and the running service live here, outside the app.
String cacheDir(String root) {
  var h = 0xcbf29ce484222325;
  for (final c in root.codeUnits) {
    h = (h ^ c) * 0x100000001b3;
  }
  final home = Platform.environment['HOME'];
  return '$home/.cache/preview_deck/${root.split('/').last}-${h.toUnsigned(32).toRadixString(16)}';
}
