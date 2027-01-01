import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'config.dart';

/// A browser without a window, spoken to over the DevTools protocol. Its
/// profile is its own, so it never touches the person's browser.
///
/// The protocol runs over pipes: on a port, every user of this computer could
/// read files through it. The browser also ends by itself when we are gone.
class Browser {
  Browser._(this._process) {
    _process.stdout.listen(_receive, onDone: _closed, onError: (_) => _closed());
    unawaited(_process.stderr.drain<void>());
    unawaited(_process.stdin.done.then((_) {}, onError: (_) => _closed()));
  }

  final Process _process;

  /// The beginning of a message whose end has not come yet.
  final _part = BytesBuilder(copy: false);
  final _waiting = <int, Completer<Map<String, Object?>>>{};
  var _id = 0;
  var alive = true;

  int get pid => _process.pid;

  static String find(String? configured) {
    final env = Platform.environment;
    final places = [
      ?configured,
      ?env['CHROME_EXECUTABLE'],
      if (Platform.isMacOS) ...[
        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        '${env['HOME']}/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
        '/Applications/Chromium.app/Contents/MacOS/Chromium',
      ] else ...[
        '/usr/bin/google-chrome',
        '/usr/bin/chromium',
        '/usr/bin/chromium-browser',
      ],
    ];
    return places.firstWhere(
      (p) => File(p).existsSync(),
      orElse: () =>
          throw const DeckError('No Chrome found. Set CHROME_EXECUTABLE or `chrome:` in the machine config.'),
    );
  }

  static Future<Browser> launch(String exe, String profile) async {
    // Chrome reads commands from file 3 and answers on file 4.
    final p = await Process.start('/bin/sh', [
      '-c',
      r'exec "$0" "$@" 3<&0 4>&1 </dev/null >/dev/null',
      exe,
      '--headless=new',
      '--remote-debugging-pipe',
      '--user-data-dir=$profile',
      '--no-first-run',
      '--no-default-browser-check',
      '--mute-audio',
      '--hide-scrollbars',
      '--disable-extensions',
      '--disable-sync',
      '--disable-component-update',
      '--disable-background-networking',
      '--disable-background-timer-throttling',
      '--disable-renderer-backgrounding',
      '--disable-backgrounding-occluded-windows',
      'about:blank',
    ]);
    final browser = Browser._(p);
    try {
      await browser.send('Browser.getVersion').timeout(const Duration(seconds: 20));
      return browser;
    } on TimeoutException {
      p.kill();
      throw const DeckError('Chrome did not start within 20 seconds.');
    } on DeckError {
      p.kill();
      throw DeckError('Chrome stopped at once (exit ${await p.exitCode}).');
    }
  }

  /// Messages end with a zero byte and arrive in pieces.
  void _receive(List<int> data) {
    var from = 0;
    for (var end = data.indexOf(0); end >= 0; end = data.indexOf(0, from)) {
      _part.add(data.sublist(from, end));
      _answer(utf8.decode(_part.takeBytes()));
      from = end + 1;
    }
    if (from < data.length) _part.add(data.sublist(from));
  }

  void _answer(String text) {
    final m = (jsonDecode(text) as Map).cast<String, Object?>();
    final c = _waiting.remove(m['id']);
    if (c == null) return;
    if (m['error'] case {'message': final String why}) {
      c.completeError(DeckError('Browser: $why'));
    } else {
      c.complete((m['result'] as Map? ?? const {}).cast());
    }
  }

  void _closed() {
    alive = false;
    for (final c in _waiting.values) {
      c.completeError(const DeckError('The browser closed.'));
    }
    _waiting.clear();
  }

  Future<Map<String, Object?>> send(
    String method, [
    Map<String, Object?> params = const {},
    String? session,
  ]) {
    if (!alive) return Future.error(const DeckError('The browser closed.'));
    final id = ++_id, c = Completer<Map<String, Object?>>();
    _waiting[id] = c;
    _process.stdin.add(
      utf8.encode(
        '${jsonEncode({'id': id, 'method': method, 'params': params, 'sessionId': ?session})}\u0000',
      ),
    );
    return c.future.timeout(
      const Duration(seconds: 40),
      onTimeout: () {
        _waiting.remove(id);
        throw DeckError('The page did not answer for 40 seconds ($method). It may be busy drawing.');
      },
    );
  }

  /// Opens a page at [width] x [height]. [before] runs ahead of the page's own code.
  Future<BrowserTab> open(String url, double width, double height, {String? before}) async {
    final target =
        (await send('Target.createTarget', {'url': 'about:blank', 'newWindow': true}))['targetId']! as String;
    final session =
        (await send('Target.attachToTarget', {'targetId': target, 'flatten': true}))['sessionId']! as String;
    final tab = BrowserTab._(this, target, session);
    await tab.resize(width, height);
    // Without this, a tab behind another one stops drawing.
    await tab.send('Emulation.setFocusEmulationEnabled', {'enabled': true});
    await tab.send('Emulation.setTouchEmulationEnabled', {'enabled': true, 'maxTouchPoints': 5});
    await tab.send('Page.enable');
    if (before != null) await tab.send('Page.addScriptToEvaluateOnNewDocument', {'source': before});
    await tab.send('Page.navigate', {'url': url});
    return tab;
  }

  Future<void> close() async {
    alive = false;
    _process.kill();
    await _process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        _process.kill(ProcessSignal.sigkill);
        return 0;
      },
    );
  }
}

class BrowserTab {
  BrowserTab._(this._browser, this._target, this._session);

  final Browser _browser;
  final String _target, _session;

  Future<Map<String, Object?>> send(String method, [Map<String, Object?> params = const {}]) =>
      _browser.send(method, params, _session);

  Future<void> resize(double width, double height) => send('Emulation.setDeviceMetricsOverride', {
    'width': width.round(),
    'height': height.round(),
    'deviceScaleFactor': 2,
    'mobile': true,
  });

  Future<Object?> eval(String js) async {
    final r = await send('Runtime.evaluate', {'expression': js, 'returnByValue': true, 'awaitPromise': true});
    if (r['exceptionDetails'] case final Map<Object?, Object?> e) {
      final what = (e['exception'] as Map?)?['description'] ?? e['text'];
      throw DeckError('The page threw: ${'$what'.split('\n').first}');
    }
    return (r['result'] as Map?)?['value'];
  }

  Future<List<int>> shot({String format = 'webp', Map<String, num>? clip}) async {
    final r = await send('Page.captureScreenshot', {
      'format': format,
      if (format == 'webp') 'quality': 82,
      if (clip != null) 'clip': {...clip, 'scale': 1},
      if (clip != null) 'captureBeyondViewport': true,
    });
    return base64Decode(r['data']! as String);
  }

  Future<void> _touch(String type, [double? x, double? y]) => send('Input.dispatchTouchEvent', {
    'type': type,
    'touchPoints': [
      if (x != null) {'x': x, 'y': y},
    ],
  });

  Future<void> tap(double x, double y) async {
    await _touch('touchStart', x, y);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await _touch('touchEnd');
  }

  /// Moves in small timed steps; an instant jump is not seen as a drag.
  Future<void> drag(double x, double y, double dx, double dy) async {
    final steps = ((dx.abs() > dy.abs() ? dx : dy).abs() / 12).ceil().clamp(6, 40);
    await _touch('touchStart', x, y);
    for (var i = 1; i <= steps; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 18));
      await _touch('touchMove', x + dx * i / steps, y + dy * i / steps);
    }
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await _touch('touchEnd');
  }

  /// Whether what is typed goes to the field at this point. With [take] the field
  /// gets the keyboard if it had not. Null when there is no field of the browser's own.
  Future<bool?> hasKeyboard(double x, double y, {bool take = false}) async =>
      await eval('''(()=>{const f=[...document.querySelectorAll('flt-semantics input,flt-semantics textarea')]
.find(e=>{const r=e.getBoundingClientRect();return r.left<=$x&&$x<=r.right&&r.top<=$y&&$y<=r.bottom});
if(!f)return null;const had=document.activeElement===f;if(!had&&$take)f.focus();return had})()''')
          as bool?;

  /// Replaces what the focused field holds.
  Future<void> type(String text) async {
    await send('Input.dispatchKeyEvent', {
      'type': 'keyDown',
      'commands': ['selectAll'],
    });
    await send('Input.dispatchKeyEvent', {'type': 'keyUp'});
    await send('Input.insertText', {'text': text});
  }

  Future<void> close() async {
    if (_browser.alive) await _browser.send('Target.closeTarget', {'targetId': _target});
  }
}
