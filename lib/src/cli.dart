import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'config.dart';
import 'daemon.dart';
import 'guard.dart';

const _help = '''
See and use a Flutter app in a browser nobody has to look at.

pdeck up                      compile and start; returns when pages can be opened
pdeck open <page> [--device iphone] [--rotate] [--lang de] [--text 1.5] [--set name=value]
                           fresh start on that page, then lists what is on screen
pdeck see                     list it again: [button] <field: value> {slider: value} text
pdeck tap "<name>"            part of a name is enough; "<name>#2" for the second one
pdeck type "<field>" "<text>"
pdeck drag "<name>" <dx> [<dy>]
pdeck scroll <dy>             px; 400 goes down the page, -400 back up
pdeck lang [de]               the open page in another language, state kept; alone: what there is
pdeck reload [--full]         show changed code, keep the page; --full starts over
pdeck shot [file.png]         picture of the open page
pdeck sheet [page ...] [--device all] [--lang de,ja] [--text 1,1.5]
                           pictures of all pages, one file to look at, and what does not fit;
                           --lang all compares every language, best with one page
pdeck status | down
pdeck init                    set up the app in this folder
pdeck check [lib/main_prod.dart ...] [build/web]
                           prove that lib/main.dart, or the entries named, and a finished web
                           build contain no preview code
pdeck sync                    refresh the copied bridge file, for apps without the package''';

Future<int> runCli(List<String> argv, {required String build, required String packageRoot}) async {
  final command = argv.firstOrNull ?? 'help';
  final bridge = '$packageRoot/lib/preview_deck.dart';
  try {
    if (Platform.isWindows) throw const DeckError('pdeck does not run on Windows yet.');
    switch (command) {
      case 'help' || '--help' || '-h':
        stdout.writeln(_help);
        return 0;
      case '--serve':
        await Daemon(argv[1], MachineConfig.load(), build, '$packageRoot/lib/src/page.html').run();
        return 0;
      case 'init':
        stdout.writeln(initApp(Directory.current.path, bridge));
        return 0;
    }
    final root = ProjectConfig.findRoot();
    switch (command) {
      case 'sync':
        stdout.writeln(syncBridge(ProjectConfig.load(root), bridge));
        return 0;
      case 'check':
        stdout.writeln(checkRelease(ProjectConfig.load(root), argv.skip(1).toList()));
        return 0;
    }
    final cache = cacheDir(root);
    var service = await _running(cache, root, command == 'up' ? build : null);
    if (service == null) {
      if (command == 'down' || command == 'status') {
        stdout.writeln('Not running.');
        return 0;
      }
      if (const {'see', 'tap', 'type', 'drag', 'scroll', 'shot'}.contains(command)) {
        throw const DeckError('Nothing is open. `pdeck open <page>` first.');
      }
      final stale = staleBridge(ProjectConfig.load(root), bridge);
      if (stale != null) stdout.writeln(stale);
      service = await _start(cache, root, build);
    }
    if (command == 'open' || command == 'reload') {
      // `open` on a cold computer just works; it says so because it takes longer.
      final code = await _send(service, const ['up', '--quiet']);
      if (code != 0) return code;
    }
    // The service runs in another folder than the person typing.
    final code = await _send(service, [
      for (final (i, a) in argv.indexed) command == 'shot' && i == 1 ? File(a).absolute.path : a,
    ]);
    if (command == 'down') await _gone(cache);
    return code;
  } on DeckError catch (e) {
    stdout.writeln(e.message);
    return 1;
  }
}

typedef _Service = ({int port, String token});

Future<_Service?> _running(String cache, String root, String? build) async {
  final f = File('$cache/daemon.json');
  if (!f.existsSync()) return null;
  try {
    final m = jsonDecode(f.readAsStringSync()) as Map, port = m['port'] as int;
    final service = (port: port, token: m['token'] as String? ?? '');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    final res = await (await client.getUrl(
      Uri.parse('http://127.0.0.1:$port/api/health'),
    )).close().timeout(const Duration(seconds: 15));
    final health = jsonDecode(await utf8.decodeStream(res)) as Map;
    client.close();
    if (health['root'] != root) return null;
    if (build == null || health['build'] == build) return service;
    await _send(service, const ['down'], quiet: true);
    await _gone(cache);
    return null;
  } on TimeoutException {
    throw const DeckError('The service is running but too busy to answer. Try again in a moment.');
  } on Exception {
    return null;
  }
}

/// Waits until a stopping service has let go of its browser and compiler.
Future<void> _gone(String cache) async {
  for (var i = 0; i < 100 && File('$cache/daemon.json').existsSync(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<_Service> _start(String cache, String root, String build) async {
  Directory(cache).createSync(recursive: true);
  final script = Platform.script.toFilePath();
  await Process.start(Platform.resolvedExecutable, [
    if (script.endsWith('.dart') || script.endsWith('.snapshot')) ...[
      // A globally activated pdeck is a snapshot that needs no package list.
      if (Platform.packageConfig case final packages?) '--packages=$packages',
      script,
    ],
    '--serve',
    root,
  ], mode: ProcessStartMode.detached);
  for (var i = 0; i < 150; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    if (await _running(cache, root, null) case final service?) return service;
  }
  final log = File('$cache/daemon.log');
  throw DeckError(
    'The service did not start; see ${log.existsSync() ? log.path : 'why with: pdeck --serve "$root"'}',
  );
}

/// Prints the answer as it comes in. It ends with a NUL and the exit code.
Future<int> _send(_Service to, List<String> argv, {bool quiet = false}) async {
  final client = HttpClient();
  final req = await client.postUrl(Uri.parse('http://127.0.0.1:${to.port}/api/cmd'));
  req.headers.set('x-pdeck-token', to.token);
  req.add(utf8.encode(jsonEncode(argv)));
  final res = await req.close();
  String? code;
  final parts = res.transform(utf8.decoder).handleError((_) {}, test: (e) => e is HttpException);
  await for (final part in parts) {
    final end = code != null ? 0 : part.indexOf('\u0000');
    if (!quiet) stdout.write(end < 0 ? part : part.substring(0, end));
    if (end >= 0) code = '${code ?? ''}${part.substring(end)}';
  }
  client.close();
  if (code == null) stdout.writeln('The service was stopped.');
  return code == null ? 2 : int.parse(code.substring(1));
}
