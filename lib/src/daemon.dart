import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'args.dart';
import 'browser.dart';
import 'config.dart';
import 'flutter_app.dart';
import 'jobs.dart';
import 'shots.dart';
import 'words.dart';

/// Runs one thing at a time.
class _Turn {
  Future<void> _last = Future.value();
  Future<T> call<T>(Future<T> Function() job) {
    final r = _last.then((_) => job());
    _last = r.then((_) {}, onError: (_) {});
    return r;
  }
}

/// The background service of one app: owns the compiler, the windowless
/// browser and the preview page. Stops by itself when nobody uses it.
class Daemon {
  Daemon(this.root, this.machine, this.build, this.pageFile)
    : project = ProjectConfig.load(root),
      cache = cacheDir(root);

  final String root, build, pageFile, cache;
  final MachineConfig machine;
  ProjectConfig project;

  // Held so that it is not collected, which would give up the lock.
  // ignore: unused_field
  RandomAccessFile? _lock;
  late final HttpServer _server;
  late final FlutterApp _app;
  late final ShotStore _shots = ShotStore('$cache/shots');
  late final _log = File('$cache/daemon.log').openWrite();

  Browser? _browser;
  Future<Browser>? _launching;
  List<Map<String, Object?>> _pages = const [];
  List<String> _states = const [];
  var _speaks = true;

  /// The entry as it was when the app last ran it.
  DateTime? _entryRead;

  // The agent's own page. The person's page lives in the person's browser.
  BrowserTab? _tab;
  Combo? _at;
  var _seen = <Item>[];

  final _agent = _Turn(), _boots = _Turn();
  final _jobs = Jobs();
  Future<void>? _drawing;
  final _listeners = <HttpResponse>{};
  String? _liveOwner;
  var _collage = '';
  ({int done, int of})? _progress;

  /// Why the app does not run, or not the way the code is now.
  String? _stuck;
  Completer<void>? _booting;

  final _clock = Stopwatch()..start();
  var _lastCommand = Duration.zero, _lastPerson = Duration.zero, _lastLook = Duration.zero;
  var _busy = 0;
  var _quitting = false;

  /// Commands can write files, so they need what only this user can read.
  final _token = [
    for (var i = 0; i < 16; i++) Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();

  String get url => 'http://127.0.0.1:${_server.port}/';

  void _note(String s) => _log.writeln('${DateTime.now().toIso8601String().substring(11, 19)} $s');

  Future<void> run() async {
    if (!await _alone()) return; // Another service of this app is running, and the log is its.
    // A crash can leave our browser behind, and it would lock its profile.
    try {
      await Process.run('pkill', ['-f', '--', RegExp.escape('--user-data-dir=$cache/browser')]);
    } on ProcessException {
      _note('no pkill here');
    }
    _stopLeftover();
    _server = await _bind(project.port ?? machine.port);
    final appPort = await _freePort(_server.port + 1);
    _app = FlutterApp(project, machine, appPort, _changed, _note);
    _pages = _remembered();
    await Process.run('chmod', ['700', cache]);
    File(
      '$cache/daemon.json',
    ).writeAsStringSync(jsonEncode({'pid': pid, 'port': _server.port, 'build': build, 'token': _token}));
    Timer.periodic(const Duration(seconds: 20), (_) => _rest());
    for (final s in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
      s.watch().listen((_) => _quit());
    }
    await for (final r in _server) {
      unawaited(
        _serve(r).catchError((Object e) async {
          _note('request failed: $e');
          try {
            r.response.statusCode = 500;
          } on StateError {
            // The answer had begun.
          }
          await r.response.close();
        }),
      );
    }
  }

  File get _compiler => File('$cache/compiler.pid');

  /// A crash can leave the compiler behind as well, and it holds a lot of memory.
  void _stopLeftover() {
    final old = _compiler.existsSync() ? int.tryParse(_compiler.readAsStringSync()) : null;
    if (old == null) return;
    _compiler.deleteSync();
    try {
      final what = '${Process.runSync('ps', ['-p', '$old', '-o', 'command=']).stdout}';
      // The number may belong to something else by now.
      if (what.contains('web-server') && what.contains(project.entry)) Process.killPid(old);
    } on ProcessException {
      _note('no ps here');
    }
  }

  /// Two commands at once may both start a service. The lock lasts as long as
  /// the process; one that is just quitting gets a moment.
  Future<bool> _alone() async {
    final f = File('$cache/lock').openSync(mode: FileMode.append);
    for (var i = 0; i < 50; i++) {
      try {
        _lock = f..lockSync();
        return true;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    return false;
  }

  static Future<HttpServer> _bind(int from) async {
    for (var p = from; p < from + 40; p += 2) {
      try {
        return await HttpServer.bind(InternetAddress.loopbackIPv4, p);
      } on SocketException {
        continue;
      }
    }
    throw DeckError('No free port between $from and ${from + 40}.');
  }

  static Future<int> _freePort(int from) async {
    for (var p = from; ; p++) {
      try {
        await (await ServerSocket.bind(InternetAddress.loopbackIPv4, p)).close();
        return p;
      } on SocketException {
        continue;
      }
    }
  }

  // ---------------------------------------------------------------- resting

  Future<void> _rest() async {
    if (_busy > 0 || _progress != null) return;
    final now = _clock.elapsed;
    Duration since(Duration t) => now - t;
    if (_tab != null && since(_lastCommand).inMinutes >= 10) await _closeTab();
    if (_tab == null && _browser != null && since(_lastCommand).inMinutes >= 2) await _closeBrowser();
    final idle = Duration(minutes: machine.idleMinutes);
    if (_app.state == AppState.ready && since(_lastCommand) >= idle && since(_lastPerson) >= idle) {
      _note('unused, stopping the compiler');
      await _closeTab();
      await _closeBrowser();
      await _app.stop();
    }
    final quit = Duration(hours: machine.quitHours);
    if (since(_lastCommand) >= quit && since(_lastLook) >= quit) await _quit();
  }

  Future<void> _closeTab() async {
    final t = _tab;
    _tab = null;
    await t?.close().catchError((_) {});
  }

  Future<void> _closeBrowser() async {
    final b = _browser;
    _browser = null;
    await b?.close();
  }

  Future<void> _quit() async {
    _quitting = true;
    await _launching?.then((_) {}, onError: (_) {});
    await _closeBrowser();
    await _app.stop();
    for (final f in [File('$cache/daemon.json'), _compiler]) {
      if (f.existsSync()) f.deleteSync();
    }
    exit(0);
  }

  // ---------------------------------------------------------------- http

  Future<void> _serve(HttpRequest r) async {
    final res = r.response, host = r.headers.value('host') ?? '', origin = r.headers.value('origin');
    if (host == 'localhost:${_server.port}' && r.method == 'GET' && r.uri.path == '/') {
      return res.redirect(Uri.parse('http://127.0.0.1:${_server.port}/'));
    }
    // Only this page and the command line; not some website in the same browser.
    if (host != '127.0.0.1:${_server.port}' || (origin != null && origin != 'http://$host')) {
      res.statusCode = 403;
      return res.close();
    }
    final path = r.uri.path;
    // Pictures in another site's page come without an origin. Following a link here is fine.
    final from = r.headers.value('sec-fetch-site'), linked = r.headers.value('sec-fetch-dest') == 'document';
    if ((from == 'cross-site' || from == 'same-site') && !(path == '/' && linked)) {
      res.statusCode = 403;
      return res.close();
    }
    if (r.method == 'GET' && path == '/') {
      res.headers.contentType = ContentType.html;
      await res.addStream(File(pageFile).openRead());
      return res.close();
    }
    if (r.method == 'GET' && path == '/collage') {
      res.headers.contentType = ContentType.html;
      res.write(_collage);
      return res.close();
    }
    if (r.method == 'GET' && path.startsWith('/shots/')) {
      return _picture(Uri.decodeComponent(path.substring(7)), res);
    }
    switch ('${r.method} $path') {
      case 'GET /api/health':
        return _json(res, {'build': build, 'root': root});
      case 'GET /api/state':
        return _json(res, _state());
      case 'GET /api/events':
        return _listen(res);
      case 'POST /api/cmd':
        if (r.headers.value('x-pdeck-token') != _token) break;
        final argv = ((jsonDecode(await utf8.decodeStream(r)) as List)).cast<String>();
        return _command(argv, res);
      case 'POST /api/awake':
        _lastLook = _clock.elapsed;
        if (r.uri.queryParameters['mode'] == 'one') _lastPerson = _clock.elapsed;
        return _json(res, null);
      case 'POST /api/live':
        return _goLive(r.uri.queryParameters['who'] ?? '', res);
      case 'POST /api/booted':
        if (_booting?.isCompleted == false) _booting!.complete();
        return _json(res, null);
      case 'POST /api/sheet':
        _lastPerson = _clock.elapsed;
        // The page names the pictures it wants, in the order it shows them.
        final usual = {for (final c in _usual()) c.key: c};
        final wanted = (jsonDecode(await utf8.decodeStream(r)) as List).map((k) => usual[k]).nonNulls;
        final job = r.uri.queryParameters['rest'] == '1' ? For.rest : For.view;
        unawaited(_draw(job, wanted).then((_) {}, onError: (Object e) => _tell({'failed': '$e'})));
        return _json(res, null);
      case 'POST /api/stop':
        _jobs.drop(For.rest);
        return _json(res, null);
      case 'POST /api/up':
        _lastPerson = _clock.elapsed;
        // What goes wrong is told to every page, see [_blame].
        unawaited(_up(_note, quiet: true).catchError((Object e) => _note('$e')));
        return _json(res, null);
    }
    res.statusCode = 404;
    return res.close();
  }

  Future<void> _json(HttpResponse res, Object? body) {
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    return res.close();
  }

  Future<void> _picture(String name, HttpResponse res) async {
    final f = File(_shots.file(name));
    if (!name.endsWith('.webp') || !f.existsSync()) {
      res.statusCode = 404;
      return res.close();
    }
    res.headers
      ..contentType = ContentType('image', 'webp')
      ..set('cache-control', 'max-age=31536000');
    await res.addStream(f.openRead());
    return res.close();
  }

  Future<void> _listen(HttpResponse res) async {
    res.bufferOutput = false;
    res.headers
      ..contentType = ContentType('text', 'event-stream', charset: 'utf-8')
      ..set('cache-control', 'no-store');
    res.write(': hi\n\n');
    _listeners.add(res);
    await res.done.catchError((_) {});
    _listeners.remove(res);
  }

  void _tell(Map<String, Object?> m) {
    for (final l in _listeners) {
      l.write('data: ${jsonEncode(m)}\n\n');
    }
  }

  void _changed() {
    if (_app.pid case final int pid) _compiler.writeAsStringSync('$pid');
    _tell({'state': _app.state.name});
  }

  /// Runs [job], and keeps what stopped it on the page until something works again.
  Future<T> _blame<T>(Future<T> Function() job) async {
    try {
      final done = await job();
      _setStuck(null);
      return done;
    } on DeckError catch (e) {
      if (!_quitting) _setStuck(e.message);
      rethrow;
    }
  }

  void _setStuck(String? why) {
    if (why == _stuck) return;
    _tell({'trouble': _stuck = why});
  }

  Map<String, Object?> _state() {
    try {
      project = ProjectConfig.load(root);
    } on DeckError catch (e) {
      _note('$e');
    }
    final mine = {for (final c in _usual()) c.key};
    return {
      'name': project.name,
      'build': build,
      'app': _app.state.name,
      'trouble': _stuck,
      'appUrl': _app.url,
      'pages': _pages,
      'devices': [for (final d in project.devices) d.toJson()],
      'langs': project.langs,
      'texts': project.texts,
      'shots': {
        for (final MapEntry(:key, :value) in _shots.shots.entries)
          if (mine.contains(key)) key: {...value}..remove('moves'),
      },
      'codeAt': codeTime(project),
      'progress': _progress == null ? null : [_progress!.done, _progress!.of],
      'rest': _jobs.now?.who == For.rest,
      'pace': _shots.pace,
    };
  }

  List<Combo> _usual() => [
    for (final p in _pages)
      for (final l in project.langs)
        for (final d in project.devices)
          for (final s in d.screens)
            for (final t in project.texts) Combo(p['id']! as String, s, l, t),
  ];

  /// Lets one window show the running app, and only once nobody else is starting one.
  Future<void> _goLive(String who, HttpResponse res) async {
    _lastPerson = _lastLook = _clock.elapsed;
    if (_liveOwner != who) {
      _liveOwner = who;
      _tell({'live': who});
    }
    try {
      if (_app.state != AppState.ready) await _blame(_app.start);
    } on DeckError catch (e) {
      return _json(res, {'failed': e.message});
    }
    final ready = Completer<void>();
    unawaited(
      _boots(() async {
        _booting = Completer();
        ready.complete();
        await _booting!.future.timeout(const Duration(seconds: 12), onTimeout: () {});
      }),
    );
    await ready.future;
    return _json(res, {'url': _app.url});
  }

  // ---------------------------------------------------------------- commands

  /// Answers in text, line by line, and ends with a NUL and the exit code.
  Future<void> _command(List<String> argv, HttpResponse res) async {
    _lastCommand = _clock.elapsed;
    _busy++;
    res.bufferOutput = false;
    res.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
    void say(String s) => res.write('$s\n');
    var code = 0;
    final news = _keepPosted(say);
    try {
      project = ProjectConfig.load(root);
      final args = Args(argv.skip(1).toList());
      switch (argv.first) {
        case 'up':
          await _up(say, quiet: args.on.contains('quiet'));
        case 'sheet':
          await _up(say, quiet: true);
          if (!await _sheetCommand(args, say)) code = 1;
        case 'status':
          say(_status());
        case 'down':
          say('Stopped.');
          Timer(const Duration(milliseconds: 100), _quit);
        case final c:
          await _agent(() => _act(c, args, say));
      }
    } on DeckError catch (e) {
      say(e.message);
      code = 1;
    } catch (e, s) {
      _note('$e\n$s');
      say('The tool itself failed: $e (details: $cache/daemon.log)');
      code = 2;
    }
    news.cancel();
    _busy--;
    _lastCommand = _clock.elapsed;
    res.write('\u0000$code');
    await res.close();
  }

  /// Silence looks like a hang, so a long wait says what it waits for.
  Timer _keepPosted(void Function(String) say) {
    final t = Stopwatch()..start();
    var told = '';
    return Timer.periodic(const Duration(seconds: 3), (n) {
      final text = switch ((_app.state, _progress)) {
        (AppState.queued, _) => 'Waiting for another build to finish',
        (AppState.compiling, _) => 'Compiling',
        (_, (:final done, :final of)) => 'Picture ${done + 1} of $of',
        _ when n.tick < 4 => '',
        _ => 'Still working',
      };
      final kind = text.replaceAll(RegExp(r'\d+'), '');
      if (kind.isEmpty || (kind == told && n.tick % 10 != 0)) return;
      told = kind;
      say('$text (${t.elapsed.inSeconds} s) …');
    });
  }

  Future<void> _up(void Function(String) say, {bool quiet = false}) async {
    final was = _app.state, t = Stopwatch()..start();
    if (_pages.isEmpty || was != AppState.ready) {
      await _blame(() async {
        await _app.start();
        await _agent(_readPages);
      });
    }
    if (quiet) return;
    say(was == AppState.ready ? 'Already running.' : 'Compiled and running (${t.elapsed.inSeconds} s).');
    say(_status());
    _checkSpeaks(project.langs);
  }

  /// Compiling is not enough: makes sure the app really comes up, and asks what it
  /// has. Opens no page, as one that is broken must not stand in the way.
  Future<void> _readPages() async {
    final read = _entryTime();
    final tab = await _load(
      _browserPage({
        'page': '',
        'lang': project.langs.first,
        'text': 1,
        'pad': [0, 0, 0, 0],
        'set': {},
      }),
      402,
      874,
      anyPage: true,
    );
    try {
      final info = jsonDecode('${await tab.eval('pdeck.info()')}') as Map;
      _pages = [for (final p in info['pages'] as List) (p as Map).cast()];
      _states = (info['states'] as List).cast();
      _speaks = info['speaks'] != false;
      File('$cache/pages.json').writeAsStringSync(jsonEncode(info));
      _entryRead = read;
    } finally {
      await tab.close();
    }
    _changed();
  }

  void _checkSpeaks(Iterable<String> langs) {
    if (_speaks || langs.every((l) => l == project.langs.first)) return;
    throw DeckError(
      '$configName lists ${project.langs.length} languages, but the app cannot switch: give `setLang` to PreviewDeck, '
      'then `pdeck reload --full`.',
    );
  }

  DateTime _entryTime() => File('$root/${project.entry}').lastModifiedSync();

  List<Map<String, Object?>> _remembered() {
    final f = File('$cache/pages.json');
    if (!f.existsSync()) return const [];
    final info = jsonDecode(f.readAsStringSync()) as Map;
    _states = (info['states'] as List).cast();
    return [for (final p in info['pages'] as List) (p as Map).cast()];
  }

  String _status() => [
    'For people: $url (stops after ${machine.idleMinutes} min without use; opening it again restarts it)',
    'App: ${_app.state.name}',
    'Pages: ${_pages.map((p) => '${p['id']} (${p['title']})').join(', ')}',
    if (_states.isNotEmpty) 'States for --set: ${_states.join(', ')}',
    'Languages for --lang: ${project.langs.first} (default)${project.langs.skip(1).map((l) => ', $l').join()}',
    'Usual: ${deviceIds(project.devices)}; text ${project.texts.map(number).join(', ')}. Other devices: ${deviceIds(project.known.where((d) => !project.devices.contains(d)))}',
    if (_at != null && _tab != null) 'Open: ${_title()}',
  ].join('\n');

  String _browserPage(Map<String, Object?> params) =>
      '${_app.url}?pdeck=${Uri.encodeComponent(jsonEncode(params))}';

  Future<Browser> _chrome() async {
    if (_quitting) throw const DeckError('The service is stopping.');
    if (_browser case final b? when b.alive) return b;
    return _launching ??= Browser.launch(
      Browser.find(machine.chrome),
      '$cache/browser',
    ).then((b) => _browser = b).whenComplete(() => _launching = null);
  }

  /// Opens the app in the windowless browser and waits until it has drawn the page.
  Future<BrowserTab> _load(String url, double w, double h, {String? before, bool anyPage = false}) =>
      _boots(() async {
        final tab = await (await _chrome()).open(url, w, h, before: before);
        final t = Stopwatch()..start();
        while (t.elapsed.inSeconds < 45) {
          final s = await tab.eval('window.pdeck ? pdeck.started() : ""');
          if (s == 'ok' || (anyPage && s == 'no such page')) return tab;
          if (s is String && s.isNotEmpty) {
            await tab.close();
            throw DeckError('The page did not open: $s');
          }
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
        await tab.close();
        throw const DeckError(
          'The app did not start within 45 seconds. Does the entry call PreviewDeck.run()?',
        );
      });

  Future<Object?> _ask(BrowserTab tab, String call) async {
    final r = jsonDecode('${await tab.eval(call)}');
    if (r case {'error': 'crashed', 'by': final by}) throw DeckError('The app threw: $by');
    return r;
  }

  Future<List<Item>> _look(BrowserTab tab) async =>
      _seen = [for (final m in await _ask(tab, 'pdeck.items()') as List) Item.fromJson(m as Map)];

  String _title() {
    final c = _at!, p = _pages.firstWhere((p) => p['id'] == c.page);
    return '${p['title']} (${c.page}) on ${c.screen.id} ${number(c.screen.w)}x${number(c.screen.h)}, ${c.lang}'
        '${c.text == 1 ? '' : ', text ${number(c.text)}'}${c.set.entries.map((e) => ', ${e.key}=${e.value}').join()}';
  }

  /// What is wrong on the page right now, or nothing.
  Future<List<String>> _trouble(BrowserTab tab) async => [
    for (final o in (await _ask(tab, 'pdeck.over()') as List).cast<Map<Object?, Object?>>()) wrong(o),
    for (final e in (await _ask(tab, 'pdeck.errors()') as List).take(4)) 'Error: $e',
  ];

  Future<void> _act(String command, Args a, void Function(String) say) async {
    if (command == 'open') return _open(a, say);
    if (!const {'see', 'tap', 'type', 'drag', 'scroll', 'shot', 'reload', 'lang'}.contains(command)) {
      throw DeckError('Unknown command "$command". Run `pdeck` for the list.');
    }
    if (command == 'reload') return _reload(a, say);
    if (command == 'lang' && a.words.isEmpty) {
      return say(
        'Have: ${project.langs.join(', ')}. ${_at == null ? 'The first one is the default.' : 'Open in ${_at!.lang}.'}',
      );
    }
    final tab = _tab;
    if (tab == null) {
      throw DeckError(
        _at == null
            ? 'Nothing is open yet. `pdeck open <page>` first.'
            : 'No page is open any more. Open it again: ${_openLine(_at!)}',
      );
    }
    switch (command) {
      case 'see':
        await _look(tab);
        say(_title());
        say(describe(_seen));
        (await _trouble(tab)).forEach(say);
      case 'lang':
        final c = _at!, now = Combo(c.page, c.screen, a.words.first, c.text, c.set);
        if (!project.langs.contains(now.lang)) {
          throw DeckError('No language "${now.lang}". Have: ${project.langs.join(', ')}');
        }
        _checkSpeaks([now.lang]);
        await _ask(tab, 'pdeck.change(${jsonEncode(jsonEncode(now.params))})');
        _at = now;
        await _look(tab);
        say(_title());
        say(describe(_seen));
        (await _trouble(tab)).forEach(say);
      case 'shot':
        final f = a.words.firstOrNull ?? '$cache/shot.png';
        File(f).writeAsBytesSync(await tab.shot(format: 'png'));
        say(File(f).absolute.path);
      case 'tap':
        await _touch(tab, a, say, const {}, (at, i) async {
          if (i.off) throw DeckError('"${i.name}" is switched off, so it was not tapped.');
          await tab.tap(at.x, at.y);
          return 'Tapped ${show(i)}.';
        });
      case 'type':
        if (a.words.isEmpty) throw const DeckError('pdeck type "<field>" "<text>"');
        final text = a.words.last;
        final field = a.words.length > 1 ? a.words.first : null;
        var name = '';
        await _touch(tab, a, say, const {'field'}, field: field, (at, i) async {
          name = i.name;
          if (i.kind != 'field') throw DeckError('${show(i)} is not a text field.');
          // Flutter takes the keyboard away from a field that is tapped again.
          if (await tab.hasKeyboard(at.x, at.y) != true) {
            await tab.tap(at.x, at.y);
            await _ask(tab, 'pdeck.settle()');
            if (await tab.hasKeyboard(at.x, at.y) == false) {
              await tab.eval('pdeck.unfocus?.()');
              await tab.hasKeyboard(at.x, at.y, take: true);
              await _ask(tab, 'pdeck.settle()');
            }
          }
          await tab.type(text);
          return 'Typed into <${i.name}>.';
        });
        final now = _seen.where((i) => i.kind == 'field' && (i.name == name || i.value == text)).firstOrNull;
        if (now == null || (now.value != text && now.name != text)) {
          throw DeckError('The field does not hold that text now${now == null ? '' : ': ${show(now)}'}');
        }
      case 'drag' || 'scroll':
        await _drag(tab, command == 'scroll', a, say);
    }
  }

  Future<void> _drag(BrowserTab tab, bool scroll, Args a, void Function(String) say) async {
    double by(String s) => double.tryParse(s) ?? (throw DeckError('"$s" is not a distance in px.'));
    if (scroll) {
      final c = _at!.screen, d = by(a.words.firstOrNull ?? '400');
      final before = await _look(tab);
      // Short strokes around the middle, clear of bars fixed to the top or bottom.
      final strokes = (d.abs() / (c.h * .3)).ceil(), dy = strokes == 0 ? 0.0 : -d / strokes;
      for (var i = 0; i < strokes; i++) {
        await tab.drag(c.w / 2, c.h / 2 - dy / 2, 0, dy);
      }
      await _ask(tab, 'pdeck.settle()');
      say(difference(before, await _look(tab)));
      return;
    }
    if (a.words.length < 2) throw const DeckError('pdeck drag "<name>" <dx> [<dy>]');
    final n = a.words.length > 2 ? 3 : 2;
    final dx = by(a.words[1]), dy = n == 3 ? by(a.words[2]) : 0.0;
    await _touch(tab, a, say, const {}, (at, i) async {
      await tab.drag(at.x, at.y, dx, dy);
      return 'Dragged ${show(i)}.';
    });
  }

  /// Finds [Args.words].first on a fresh look at the screen, touches it and says what changed.
  Future<void> _touch(
    BrowserTab tab,
    Args a,
    void Function(String) say,
    Set<String> kinds,
    Future<String> Function(({double x, double y}) at, Item item) act, {
    String? field,
  }) async {
    final before = await _look(tab);
    Item item;
    if (kinds.isNotEmpty && field == null) {
      final all = before.where((i) => kinds.contains(i.kind)).toList();
      if (all.length != 1) {
        throw DeckError('There are ${all.length} fields here: ${all.map(show).join(' ')}. Name one.');
      }
      item = all.single;
    } else {
      item = pick(before, field ?? a.words.firstOrNull ?? '', kinds: kinds);
    }
    var p = await _ask(tab, 'pdeck.point(${item.id})') as Map;
    if (item.behind && p['error'] == null) {
      // It was further down a list; now that it is in view it has its real kind.
      item = pick(await _look(tab), field ?? a.words.first, kinds: kinds);
      p = await _ask(tab, 'pdeck.point(${item.id})') as Map;
    }
    switch (p['error']) {
      case 'blocked':
        throw DeckError('Blocked: "${item.name}" is covered by ${p['by']}. Nothing was touched.');
      case 'offscreen':
        throw DeckError('"${item.name}" is outside the screen and could not be scrolled into view.');
      case 'gone':
        throw DeckError('"${item.name}" went away while looking for it. Try again.');
    }
    final did = await act((x: (p['x'] as num).toDouble(), y: (p['y'] as num).toDouble()), item);
    await _ask(tab, 'pdeck.settle()');
    say('$did ${difference(before, await _look(tab))}');
    (await _trouble(tab)).forEach(say);
  }

  String _openLine(Combo c) => [
    'pdeck open ${c.page}',
    '--device ${c.screen.device.id}',
    if (c.screen.id.endsWith('-turned')) '--rotate',
    '--lang ${c.lang}',
    if (c.text != 1) '--text ${number(c.text)}',
    for (final e in c.set.entries) '--set ${e.key}=${e.value}',
  ].join(' ');

  void _checkPage(String id) {
    if (_pages.every((p) => p['id'] != id)) {
      throw DeckError(
        'No page "$id". Have: ${_pages.map((p) => '${p['id']} (${p['title']})').join(', ')}. '
        'If it is new in the code, run `pdeck reload --full`.',
      );
    }
  }

  void _checkStates(Map<String, String> set) {
    for (final k in set.keys) {
      if (!_states.contains(k)) throw DeckError('No state "$k". Have: ${_states.join(', ')}');
    }
  }

  Future<void> _open(Args a, void Function(String) say) async {
    if (_app.state != AppState.ready || _pages.isEmpty) {
      throw const DeckError('Not running. `pdeck up` first.');
    }
    final page =
        a.words.firstOrNull ?? (throw DeckError('Which page? ${_pages.map((p) => p['id']).join(', ')}'));
    _checkPage(page);
    _checkStates(a.set);
    final device = a.devices(project).first, turned = a.on.contains('rotate');
    if (turned && device.turnedSafe == null) throw DeckError('${device.id} is only shown upright.');
    final c = Combo(page, device.screen(turned: turned), a.langs(project).first, a.texts([1]).first, a.set);
    // A new page every time: no static variables left over, and hot reload loses its
    // connection when a page navigates in place.
    _checkSpeaks([c.lang]);
    await _closeTab();
    _at = null;
    final tab = _tab = await _load(_browserPage(c.params), c.screen.w, c.screen.h);
    _at = c;
    await _look(tab);
    say(_title());
    say(describe(_seen));
    (await _trouble(tab)).forEach(say);
  }

  Future<void> _reload(Args a, void Function(String) say) async {
    if (_app.state != AppState.ready) throw const DeckError('Not running. `pdeck up` first.');
    // Hot reload does not run `main` again, so new pages would not show up.
    final t = Stopwatch()..start(), edited = _entryRead != null && _entryTime() != _entryRead;
    final full = edited || a.on.contains('full');
    final tab = _tab, before = _seen;
    final why = await _app.reload(full: full);
    if (why != null) {
      await _blame(() => throw DeckError('Not reloaded, the old code is still showing.\n$why'));
    }
    _setStuck(null);
    _tell({'redraw': true});
    if (full) {
      await _closeTab();
      await _readPages();
      if (_at case final c? when tab != null && _pages.any((p) => p['id'] == c.page)) {
        _tab = await _load(_browserPage(c.params), c.screen.w, c.screen.h);
      }
    } else if (tab != null) {
      await _ask(tab, 'pdeck.redraw()');
    }
    say(
      '${full ? 'Started over' : 'Reloaded'} in ${t.elapsedMilliseconds} ms'
      '${edited ? ', as ${project.entry} changed' : ''}.${_tab == null ? ' No page is open.' : ''}',
    );
    if (edited) say('Pages: ${_pages.map((p) => '${p['id']} (${p['title']})').join(', ')}');
    _checkSpeaks(project.langs);
    if (_tab case final tab?) {
      if (before.isNotEmpty) say(difference(before, await _look(tab)));
      (await _trouble(tab)).forEach(say);
    }
  }

  // ---------------------------------------------------------------- pictures

  /// False when a picture is missing.
  Future<bool> _sheetCommand(Args a, void Function(String) say) async {
    final pages = a.words.isEmpty ? [for (final p in _pages) p['id']! as String] : a.words;
    pages.forEach(_checkPage);
    _checkStates(a.set);
    final combos = [
      for (final p in pages)
        for (final l in a.langs(project))
          for (final t in a.texts(project.texts))
            for (final d in a.devices(project))
              for (final s
                  in d.crease && a.values['device']?.contains(d.id) == true ? [d.screen()] : d.screens)
                Combo(p, s, l, t, a.set),
    ];
    _checkSpeaks(combos.map((c) => c.lang));
    final t = Stopwatch()..start();
    final bad = await _draw(For.command, combos);
    final got = combos.where((c) => !_shots.failed(c.key)).toList();
    say(
      '${got.length} ${got.length == 1 ? 'picture' : 'pictures'} in ${t.elapsed.inSeconds} s, all in one: ${await _together(combos)}',
    );
    bad.forEach(say);
    String all(Iterable<String> l) => l.toSet().join(', ');
    final over = got.where((c) => _shots.shots[c.key]?['over'] != null).toList();
    say(
      'Looked at ${all(got.map((c) => c.screen.id))}; ${all(got.map((c) => c.lang))}; text ${all(got.map((c) => number(c.text)))}. '
      '${over.isEmpty ? 'Nothing overflows there.' : 'Does not fit:'}',
    );
    for (final c in over) {
      for (final o in _shots.shots[c.key]!['over']! as List) {
        say('  ${c.page} on ${c.screen.id}, ${c.lang}, text ${number(c.text)}: ${wrong(o as Map)}');
      }
    }
    for (final c in got) {
      for (final e in _shots.shots[c.key]!['errors'] as List? ?? const []) {
        say('Error on ${c.page}, ${c.screen.id}, ${c.lang}, text ${number(c.text)}: $e');
      }
    }
    return bad.isEmpty;
  }

  /// Takes the pictures; returns what went wrong, one line each.
  Future<List<String>> _draw(For who, Iterable<Combo> combos) {
    final job = _jobs.add(Job(who, combos));
    void go() => _drawing ??= _drawAll().whenComplete(() {
      _drawing = null;
      // Something was asked for while the last one was being put away.
      if (!_jobs.isEmpty) go();
    });
    go();
    return job.end;
  }

  Future<void> _drawAll() async {
    BrowserTab? tab, judge;
    final changed = <String>{};
    try {
      _step(_jobs.now);
      await _up(_note, quiet: true);
      judge = await (await _chrome()).open('about:blank', 400, 400);
      await judge.eval(_judge);
      final commit = commitOf(root);
      while (!_jobs.isEmpty) {
        final job = _jobs.now!;
        final c = job.todo.first;
        // Somebody more urgent may have had it drawn in the meantime.
        final at = _shots.shots[c.key]?['at'] as int? ?? 0;
        if (at < job.asked) {
          _step(job);
          for (var go = 1; go <= 2; go++) {
            try {
              tab = await _take(c, tab, judge, commit, changed);
              break;
            } on DeckError catch (e) {
              if (_quitting) rethrow;
              await tab?.close().catchError((_) {});
              tab = null;
              if (go == 1) continue;
              _shots.fail(c);
              job.bad.add(
                'No picture of ${c.page} on ${c.screen.id}, ${c.lang}, text ${number(c.text)}, tried twice: $e',
              );
            }
          }
        }
        job.todo.remove(c);
        _tell({
          'shot': c.key,
          'is': {...?_shots.shots[c.key]}..remove('moves'),
        });
        if (job.todo.isEmpty) _jobs.finish(job);
      }
    } catch (e) {
      _jobs.fail(e);
    } finally {
      _shots.save();
      _progress = null;
      await tab?.close().catchError((_) {});
      await judge?.close().catchError((_) {});
      _tell({'pictures': true});
    }
  }

  void _step(Job? job) {
    if (job == null) return;
    _progress = (done: job.done, of: job.of);
    _tell({
      'progress': [job.done, job.of],
      'rest': job.who == For.rest,
    });
  }

  /// Takes one picture in [tab], or in a new one, which it returns.
  Future<BrowserTab> _take(
    Combo c,
    BrowserTab? tab,
    BrowserTab judge,
    String commit,
    Set<String> changed,
  ) async {
    final t = Stopwatch()..start();
    if (tab == null) {
      tab = await _load(_browserPage(c.params), c.screen.w, c.screen.h, before: _standStill(project.clock));
    } else {
      await tab.resize(c.screen.w, c.screen.h);
    }
    final page = tab;
    await page.eval('__again()');
    final open = 'pdeck.open(${jsonEncode(jsonEncode(c.params))})';
    var said = await _ask(page, open);
    // A font still on its way would leave boxes for letters, once per new letter.
    for (var n = 0; n < 2 && said == '' && await page.eval('__fonts()') == true; n++) {
      _note('${c.key}: waited for fonts');
      await page.eval('__again()');
      said = await _ask(page, open);
    }
    if (said != '') throw DeckError('$said');
    final over = await _ask(page, 'pdeck.over()') as List;
    final errors = await _ask(page, 'pdeck.errors()') as List;
    final image = await page.shot();
    final taken = t.elapsedMilliseconds;
    // Parts that move by themselves are remembered from earlier runs and
    // looked for again only when a difference is left over.
    var moves = _shots.shots[c.key]?['moves'] as List? ?? const [];
    var watched = false;
    await _shots.put(c, image, over, commit, (a, b) async {
      final pair = '"${base64Encode(a)}","${base64Encode(b)}"';
      Future<bool> same() async => await judge.eval('same($pair,${jsonEncode(moves)})') == true;
      if (await same()) return true;
      // Once a page has really changed, its other sizes need no second look.
      if (watched || changed.contains(c.page)) return false;
      watched = true;
      final more = jsonEncode([base64Encode(image), ...await _watch(page, c)]);
      moves = {...moves, ...await judge.eval('moving($more)') as List}.toList();
      if (await same()) return true;
      changed.add(c.page);
      return false;
    });
    _note('${c.key}: picture $taken ms, compared ${t.elapsedMilliseconds - taken} ms');
    _shots.shots[c.key]!['ms'] = t.elapsedMilliseconds;
    if (errors.isNotEmpty) _shots.shots[c.key]!['errors'] = errors.take(3).toList();
    if (moves.isNotEmpty) _shots.shots[c.key]!['moves'] = moves;
    return page;
  }

  /// More pictures of the same page: opened again with other dice, then a moment later.
  Future<List<String>> _watch(BrowserTab tab, Combo c) async {
    final more = <String>[];
    for (var n = 1; n <= 6; n++) {
      if (n <= 2) {
        await tab.eval('__again($n)');
        await _ask(tab, 'pdeck.open(${jsonEncode(jsonEncode(c.params))})');
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 220));
      }
      more.add(base64Encode(await tab.shot()));
    }
    return more;
  }

  /// One image with every picture of this run, for an agent that wants to look once.
  Future<String> _together(List<Combo> combos) async {
    final rows = <String, List<Combo>>{};
    int kinds(String Function(Combo c) of) => combos.map(of).toSet().length;
    final sizes = kinds((c) => c.screen.id) > 1, langs = kinds((c) => c.lang) > 1;
    // Sizes of a page belong side by side, and so do its languages.
    final wide = sizes || (langs && kinds((c) => c.page) > 1);
    for (final c in combos) {
      (rows[!wide ? '' : [c.page, if (sizes) c.lang, number(c.text)].join(' ')] ??= []).add(c);
    }
    final tall = rows.length == 1 && combos.length <= 8 ? 560 : 330;
    // Only what differs between the pictures: a long label would widen its column.
    String label(Combo c) =>
        const HtmlEscape().convert([c.page, if (sizes) c.screen.id, if (langs) c.lang].join(' · '));
    // All languages of one page make two even rows.
    final first = combos.first.screen, half = langs && combos.length > 4 && combos.length <= 8;
    final room = wide
        ? 'none'
        : half
        ? '${((combos.length + 1) ~/ 2) * (tall * first.w / first.h + 20)}px'
        : '1700px';
    final html = StringBuffer(
      '<style>body{margin:24px;background:#f4f4f2;font:13px -apple-system,sans-serif;color:#26282c;width:max-content;max-width:$room}'
      'div{display:flex;flex-wrap:${wide ? 'nowrap' : 'wrap'};gap:20px;margin-bottom:22px}figure{margin:0;position:relative}'
      'img{display:block;height:${tall}px;border-radius:10px}i{position:absolute;border:2px solid #d9532c;border-radius:4px;box-sizing:border-box}'
      'p{margin:0;border-radius:10px;background:#e6e6e2;display:grid;place-items:center}figcaption{padding-top:6px;white-space:nowrap}b{display:block;color:#d9532c}</style>',
    );
    for (final row in rows.values) {
      html.write('<div>');
      for (final c in row) {
        final s = _shots.shots[c.key];
        if (s == null || _shots.failed(c.key)) {
          html.write(
            '<figure><p style="height:${tall}px;width:${tall * c.screen.w / c.screen.h}px">no picture</p>'
            '<figcaption>${label(c)}</figcaption></figure>',
          );
          continue;
        }
        final over = (s['over'] as List?)?.first as Map?;
        html.write('<figure><img src="${url}shots/${Uri.encodeComponent(c.key)}.webp?${s['at']}">');
        if (over?['rect'] case [
          final num x,
          final num y,
          final num w,
          final num h,
        ] when over?['out'] == null) {
          final k = tall / c.screen.h;
          html.write('<i style="left:${x * k}px;top:${y * k}px;width:${w * k}px;height:${h * k}px"></i>');
        }
        html.write(
          '<figcaption>${label(c)}${c.text == 1 ? '' : ' · ${number(c.text)}x'}'
          '${over == null ? '' : ' <b>${mark(over)}</b>'}</figcaption></figure>',
        );
      }
      html.write('</div>');
    }
    _collage = '<!doctype html><meta charset="utf-8">$html';
    final tab = await (await _chrome()).open('${url}collage', 1700, 900);
    try {
      const done = 'location.pathname=="/collage"&&document.readyState=="complete"';
      for (var i = 0; i < 200 && await tab.eval(done) != true; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final size =
          jsonDecode(
                '${await tab.eval('JSON.stringify([document.body.scrollWidth+48,document.body.scrollHeight+48])')}',
              )
              as List;
      final w = size[0] as num, h = size[1] as num;
      // Chrome cannot draw images larger than this in one go.
      await tab.send('Emulation.setDeviceMetricsOverride', {
        'width': w.round(),
        'height': h.round(),
        'deviceScaleFactor': w > 3000 || h > 3000 ? 1 : 1.5,
        'mobile': false,
      });
      final f = File('$cache/sheet.png')..writeAsBytesSync(await tab.shot(format: 'png'));
      return f.path;
    } finally {
      await tab.close();
    }
  }
}

/// Same date and same dice for every picture, so only real changes show up.
String _standStill(String clock) =>
    '''
(()=>{const t=Date.parse(${jsonEncode(clock)}),D=Date;let s=7;
window.Date=class extends D{constructor(...a){a.length?super(...a):super(t)}static now(){return t}};
Math.random=()=>(s=s*16807%2147483647)/2147483647;window.__again=(n=0)=>{s=7+n*1000};
const f=window.fetch,w=new Set();window.fetch=(...a)=>{const r=f(...a);if(/fonts\\.gstatic|\\.(woff2?|[ot]tf)\\b/.test(a[0]?.url??a[0])){w.add(r);r.catch(()=>{}).finally(()=>w.delete(r))}return r};
window.__fonts=async()=>{if(!w.size)return false;await Promise.race([Promise.allSettled([...w]),new Promise(r=>setTimeout(r,5000))]);await new Promise(r=>setTimeout(r,200));return true}})()''';

/// Pictures count as the same when hardly any pixel differs clearly outside
/// the blocks known to move: animations and random content.
const _judge = '''
{const px=async s=>{const i=new Image();i.src='data:image/webp;base64,'+s;await i.decode();const w=i.width>>2,h=i.height>>2,c=new OffscreenCanvas(w,h).getContext('2d');c.imageSmoothingQuality='high';c.drawImage(i,0,0,w,h);return c.getImageData(0,0,w,h)};
const each=(p,q,f)=>{const w=p.width;for(let i=0;i<p.data.length;i+=4)if(Math.abs(p.data[i]-q.data[i])+Math.abs(p.data[i+1]-q.data[i+1])+Math.abs(p.data[i+2]-q.data[i+2])>60)f((i/4%w)>>3,(i/4/w|0)>>3)};
window.same=async(a,b,moves)=>{if(a===b)return true;const p=await px(a),q=await px(b);if(p.width!==q.width||p.height!==q.height)return false;
const m=new Set(moves);let n=0;each(p,q,(x,y)=>{if(!m.has(y*1000+x))n++});return n/(p.width*p.height)<.0004};
window.moving=async l=>{const m=new Set();let last=await px(l[0]);for(const s of l.slice(1)){const n=await px(s);each(last,n,(x,y)=>{for(let u=-1;u<2;u++)for(let v=-1;v<2;v++)m.add((y+v)*1000+x+u)});last=n}return[...m]}}''';
