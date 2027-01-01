import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'config.dart';

enum AppState { off, queued, compiling, ready }

/// The app's own `flutter run -d web-server`, over its `--machine` protocol.
class FlutterApp {
  FlutterApp(this.project, this.machine, this.port, this.onState, this.log);

  final ProjectConfig project;
  final MachineConfig machine;
  final int port;
  final void Function() onState;
  final void Function(String) log;

  Process? _process;
  String? _appId;
  var _id = 0;
  final _replies = <int, Completer<Map<Object?, Object?>>>{};
  final _said = <String>[];
  Future<void>? _starting;
  AppState state = AppState.off;

  /// Our place in the build queue, until the app is compiled.
  Process? _gate;

  String get url => 'http://127.0.0.1:$port/';
  int? get pid => _process?.pid;

  void _set(AppState s) {
    state = s;
    onState();
  }

  /// Returns once the app is compiled. Callers that come in meanwhile wait for the same build.
  Future<void> start() {
    if (state == AppState.ready) return Future.value();
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<void> _start() async {
    if (!Directory('${project.root}/web').existsSync()) {
      throw const DeckError('This app has no web/ folder. `flutter create . --platforms web` adds one.');
    }
    if (!File('${project.root}/${project.entry}').existsSync()) {
      throw DeckError(
        'There is no ${project.entry}. Write it as the README shows, or fix `entry:` in $configName.',
      );
    }
    _checkMemory();
    Process? gate;
    try {
      if (machine.buildGate case final String command) {
        _set(AppState.queued);
        gate = _gate = await Process.start('/bin/sh', ['-c', command], workingDirectory: project.root);
        gate.stderr.transform(utf8.decoder).listen(log);
        final turn = Completer<bool>();
        gate.stdout.listen(
          (_) => turn.isCompleted ? null : turn.complete(true),
          onDone: () {
            if (!turn.isCompleted) turn.complete(false);
          },
        );
        if (!await turn.future) {
          throw const DeckError('The build queue did not let us in (build_gate ended early).');
        }
      }
      _set(AppState.compiling);
      await _compile();
      _set(AppState.ready);
    } catch (_) {
      await stop();
      rethrow;
    } finally {
      _gate = null;
      await gate?.stdin.close().catchError((_) {});
    }
  }

  Future<void> _compile() async {
    final command = [
      if (machine.nice > 0) ...['nice', '-n', '${machine.nice}'],
      ...machine.flutter.split(' '),
      ...['run', ...project.flutterArgs, '--machine', '--no-web-resources-cdn'],
      // Last, so that no argument of the app can open it to the network; `--` is refused.
      ...['-d', 'web-server', '--web-hostname', '127.0.0.1', '--web-port', '$port'],
      ...['-t', project.entry],
    ];
    _said.clear();
    final Process p;
    try {
      p = _process = await Process.start(command.first, command.sublist(1), workingDirectory: project.root);
    } on ProcessException catch (e) {
      throw DeckError(
        'Could not run `${machine.flutter}`: ${e.message}. Set `flutter:` in ${MachineConfig.path}.',
      );
    }
    final up = Completer<void>();
    void fail() {
      if (!up.isCompleted) up.completeError(DeckError('The app does not compile.\n${complaints()}'));
    }

    void line(String l) {
      log(l);
      if (l.startsWith('[{')) {
        final m = (jsonDecode(l) as List).first as Map;
        final params = m['params'] as Map? ?? const {};
        if (m['id'] case final int id) _replies.remove(id)?.complete(m);
        if (m['event'] == 'app.start') _appId = params['appId'] as String?;
        if (m['event'] == 'app.webLaunchUrl' && !up.isCompleted) up.complete();
      } else {
        _said.add(l);
        if (l.contains('Failed to compile application')) fail();
      }
    }

    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(line);
    p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(line);
    unawaited(
      p.exitCode.then((c) {
        log('flutter ended: $c');
        fail();
        if (_process != p) return;
        _process = null;
        for (final r in _replies.values) {
          r.complete({'error': 'flutter stopped'});
        }
        _replies.clear();
        _set(AppState.off);
      }),
    );
    await up.future;
  }

  /// The compiler's own words, without the code frames around them.
  String complaints() {
    final bad = _said
        .where((l) => RegExp(r'(\.dart:\d+:\d+: )?Error: |^Error|^Because|rror:').hasMatch(l))
        .toSet();
    final all = bad.isEmpty
        ? _said.where((l) => l.trim().isNotEmpty).toList().reversed.take(6).toList().reversed
        : bad;
    return [...all.take(6), if (all.length > 6) '… ${all.length - 6} more'].join('\n');
  }

  /// Hands changed code to every open page. Null when it worked.
  Future<String?> reload({bool full = false}) async {
    _said.clear();
    final id = ++_id, c = _replies[id] = Completer();
    _process!.stdin.writeln(
      jsonEncode([
        {
          'id': id,
          'method': 'app.restart',
          'params': {'appId': _appId, 'fullRestart': full, 'pause': false, 'reason': 'manual'},
        },
      ]),
    );
    final m = await c.future.timeout(
      const Duration(seconds: 60),
      onTimeout: () {
        _replies.remove(id);
        return {'error': 'no answer for 60 seconds'};
      },
    );
    final result = m['result'];
    if (result is Map && result['code'] == 0) return null;
    final said = complaints();
    return said.isEmpty ? '${result is Map ? result['message'] : m['error']}' : said;
  }

  Future<void> stop() async {
    _gate?.kill();
    final p = _process;
    _process = null;
    if (p != null) {
      p.stdin.writeln(
        jsonEncode([
          {'id': ++_id, 'method': 'daemon.shutdown'},
        ]),
      );
      await p.exitCode.timeout(
        const Duration(seconds: 4),
        onTimeout: () {
          p.kill();
          return 0;
        },
      );
    }
    _set(AppState.off);
  }

  void _checkMemory() {
    final free = freeGb();
    if (machine.minFreeGb > 0 && free != null && free < machine.minFreeGb) {
      throw DeckError(
        'Only ${free.toStringAsFixed(1)} GB of memory is free and this computer asks for ${machine.minFreeGb} GB, so nothing was started.',
      );
    }
  }
}

/// Memory the system can hand out, or null where we cannot tell.
double? freeGb() {
  if (!Platform.isMacOS) return null;
  final free = RegExp(
    r'percentage: (\d+)',
  ).firstMatch('${Process.runSync('memory_pressure', ['-Q']).stdout}')?[1];
  final total = int.tryParse('${Process.runSync('sysctl', ['-n', 'hw.memsize']).stdout}'.trim());
  return free == null || total == null ? null : total / (1 << 30) * int.parse(free) / 100;
}
