/// The app side of the `pdeck` command: registers the pages worth looking at and
/// answers the tool's questions (what is on screen, where is this button, what
/// does not fit).
///
/// Use [PreviewDeck] in an entry of its own, such as `lib/main_preview.dart`.
/// It works in web debug builds only. Keep it out of `lib/main.dart`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// One page in the overview.
class DeckPage {
  /// A page that [open] leads to, starting from a freshly started app.
  const DeckPage(this.id, this.title, this.open, {this.wait = false});

  /// What the command line calls it: `pdeck open <id>`.
  final String id;

  /// What people see under its picture.
  final String title;

  /// Goes to the page, for example with `Navigator.push`. The context is the one
  /// of the app's first navigator. Leave it empty for the page the app starts on.
  final FutureOr<void> Function(BuildContext context) open;

  /// Whether the page is only worth looking at once the future of [open]
  /// completes. Not for sheets and routes, whose futures complete on closing.
  final bool wait;
}

/// What an app tells the tool about itself.
///
/// ```dart
/// void main() {
///   WidgetsFlutterBinding.ensureInitialized();
///   PreviewDeck(
///     app: () => const MyApp(),
///     pages: [
///       DeckPage('home', 'Home', (context) {}),
///       DeckPage('settings', 'Settings', (context) {
///         Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
///       }),
///     ],
///   ).run();
/// }
/// ```
class PreviewDeck {
  /// Describes the app; [run] starts it.
  const PreviewDeck({
    required this.pages,
    required this.app,
    this.navigatorKey,
    this.prepare,
    this.setLang,
    this.states = const {},
  });

  /// The pages to show, in this order.
  final List<DeckPage> pages;

  /// The navigator whose context [DeckPage.open] gets. Only needed when that is
  /// not the first one in the app.
  final GlobalKey<NavigatorState>? navigatorKey;

  /// Builds the whole app, providers included. Called again on every restart.
  final Widget Function() app;

  /// Runs before every start, after `localStorage` was cleared, which is where
  /// `shared_preferences` lives. Reload caches of it here, reset what else the app
  /// stores (IndexedDB is kept), and skip first-run guides and launch popups.
  final FutureOr<void> Function()? prepare;

  /// Switches the app to one of the `langs` in `preview_deck.yaml`. Needed once
  /// there is more than one.
  final FutureOr<void> Function(String lang)? setLang;

  /// Switches such as `{'pro': (v) => setPro(v == '1')}`, used as `--set pro=1`.
  final Map<String, FutureOr<void> Function(String value)> states;

  /// True when the page was opened by the `pdeck` tool.
  /// For an app that has a web entry of its own already:
  /// `if (PreviewDeck.on) return deck.run();`
  static bool get on => kDebugMode && Uri.base.queryParameters.containsKey('pdeck');

  /// Lets a mouse drag lists the way a finger does. Pass it to your `MaterialApp`.
  static ScrollBehavior get scrollBehavior =>
      const ScrollBehavior().copyWith(dragDevices: PointerDeviceKind.values.toSet(), scrollbars: false);

  /// Starts the app under the tool's control. Call it instead of `runApp`.
  /// Opened in any other way, and in release builds, it only starts the app.
  Future<void> run() async {
    if (on) return _Bridge(this).run();
    // The marker has to survive in a release build, for `pdeck check` to find.
    debugPrint('$_marker: not opened by pdeck, starting the app alone');
    runApp(app());
  }
}

/// Marks a bundle that contains preview code; `pdeck check` searches for it.
const _marker = 'preview_deck.bridge';

class _Node {
  _Node(this.kind, this.name, this.value, this.ro, {this.off = false, this.on = false});
  final String kind, name, value;
  final RenderObject ro;
  final bool off, on;
}

class _Bridge {
  _Bridge(this.app);

  final PreviewDeck app;
  final _shown = ValueNotifier<int?>(null);
  final _params = ValueNotifier<Map<String, Object?>>(const {});
  final _errors = <String>{};
  var _nodes = <_Node>[];
  var _starts = 0, _fontChanges = 0;
  var _started = '';
  Future<void> _queue = Future.value();

  WidgetsBinding get _binding => WidgetsBinding.instance;
  Size get _screen {
    final v = _binding.platformDispatcher.views.first;
    return v.physicalSize / v.devicePixelRatio;
  }

  Future<void> run() async {
    // A desktop browser would get desktop spacing, unlike the pictures and a phone.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    // Nobody needs to be told that this is a debug build, least of all in pictures.
    WidgetsApp.debugAllowBannerOverride = false;
    _hookErrors();
    if (_inFrame) _tellParent({'did': 'main'});
    PaintingBinding.instance.systemFonts.addListener(() => _fontChanges++);
    runApp(ListenableBuilder(listenable: Listenable.merge([_shown, _params]), builder: _root));
    _exports();
    final failed = await _open(_decode(Uri.base.queryParameters['pdeck']!)).catchError((Object e) => '$e');
    _started = failed.isEmpty ? 'ok' : failed;
    if (_inFrame) _followParent();
  }

  Widget _root(BuildContext context, _) {
    final pad = [
      for (final v in _params.value['pad'] as List? ?? const [0, 0, 0, 0]) (v as num).toDouble(),
    ];
    final safe = EdgeInsets.fromLTRB(pad[3], pad[0], pad[1], pad[2]);
    return MediaQuery(
      data: MediaQueryData.fromView(View.of(context)).copyWith(
        padding: safe,
        viewPadding: safe,
        textScaler: TextScaler.linear((_params.value['text'] as num? ?? 1).toDouble()),
      ),
      child: _shown.value == null
          ? const SizedBox.expand()
          : KeyedSubtree(key: ValueKey(_shown.value), child: app.app()),
    );
  }

  // ---------------------------------------------------------------- start

  /// Starts the app over and opens a page. One at a time.
  Future<String> _open(Map<String, Object?> p) {
    final done = _queue.then<String>((_) async {
      final fonts = _fontChanges;
      final failed = await _openNow(p);
      // The browser fetches fonts for non-Latin text on first use. Flutter keeps
      // the height it had guessed without them, which shows up as an overflow
      // no phone has. Everything is in place the second time.
      return failed.isEmpty && _fontChanges != fonts ? await _openNow(p) : failed;
    });
    _queue = done.then((_) {}, onError: (_) {});
    return done;
  }

  Future<String> _openNow(Map<String, Object?> p) async {
    final page = app.pages.where((e) => e.id == p['page']).firstOrNull;
    if (page == null) return 'no such page';
    // The empty frame in between matters: a navigator key that is still mounted
    // would carry the old routes over into the new app.
    _shown.value = null;
    await _binding.endOfFrame;
    _storage.clear();
    _errors.clear();
    _params.value = p;
    await app.prepare?.call();
    await app.setLang?.call(p['lang'] as String);
    _shown.value = ++_starts;
    await _binding.endOfFrame;
    for (final MapEntry(:key, :value) in (p['set'] as Map? ?? const {}).entries) {
      await app.states[key]?.call('$value');
    }
    await _binding.endOfFrame;
    // An app may show something else first while it loads.
    final patience = Stopwatch()..start();
    var ctx = _navigator();
    while (ctx == null && patience.elapsed.inSeconds < 10) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      ctx = _navigator();
    }
    if (ctx == null || !ctx.mounted) return 'the app did not start: ${_errors.firstOrNull ?? 'no navigator'}';
    final at = ctx;
    Object? broke;
    final opened = Future.sync(() => page.open(at)).then<void>(
      (_) {},
      onError: (Object e, StackTrace s) {
        // See [_error]: no fault of the page.
        if (e is! MissingPluginException) broke = e;
        _error(e, s);
      },
    );
    page.wait ? await opened.timeout(const Duration(seconds: 30)) : unawaited(opened);
    await _settle();
    return broke == null ? '' : '$broke';
  }

  BuildContext? _navigator() {
    if (app.navigatorKey case final key?) return key.currentContext;
    BuildContext? found;
    void look(Element e) {
      if (found != null) return;
      e is StatefulElement && e.state is NavigatorState ? found = e : e.visitChildren(look);
    }

    _binding.rootElement?.visitChildren(look);
    return found;
  }

  /// Applies device, text size or language to the running app, state kept.
  Future<String> _change(Map<String, Object?> p) async {
    final lang = p['lang'] as String, other = lang != _params.value['lang'];
    if (other) await app.setLang?.call(lang);
    _params.value = p;
    // As after a hot reload: texts that were looked up without listening change too.
    if (other) await _binding.reassembleApplication();
    final fonts = _fontChanges;
    await _settle();
    if (_fontChanges != fonts) {
      await _binding.reassembleApplication();
      await _settle(800);
    }
    return '';
  }

  /// Waits until texts stop moving and pictures have arrived. Endless
  /// animations never go idle, so "no frame scheduled" is no use here.
  Future<void> _settle([int capMs = 2500]) async {
    final clock = Stopwatch()..start();
    var last = '', same = 0;
    while (clock.elapsedMilliseconds < capMs && same < 3) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await _binding.endOfFrame;
      final now = _look() ?? '';
      // A picture from a slow server should not hold everything up.
      same = now == last && (now != '' || clock.elapsedMilliseconds > 1500) ? same + 1 : 0;
      last = now;
    }
  }

  /// A cheap fingerprint of the screen, or null while pictures are loading.
  String? _look() {
    final s = StringBuffer();
    var loading = false;
    _walk((ro) {
      if (ro is RenderParagraph && ro.hasSize) {
        final at = ro.localToGlobal(Offset.zero);
        s.write('${ro.text.toPlainText()}@${at.dx.round()},${at.dy.round()};');
      } else if (ro is RenderImage && ro.image == null && ro.hasSize && !ro.size.isEmpty) {
        loading = true;
      }
    });
    return loading ? null : s.toString();
  }

  // ---------------------------------------------------------------- render tree

  /// Visits what is laid out and not switched off (offstage, fully transparent).
  void _walk(void Function(RenderObject) visit) {
    void go(RenderObject ro) {
      visit(ro);
      ro is RenderExcludeSemantics ? ro.visitChildren(go) : ro.visitChildrenForSemantics(go);
    }

    _binding.renderViews.forEach(go);
  }

  Rect _rectOf(RenderObject ro) => MatrixUtils.transformRect(ro.getTransformTo(null), ro.semanticBounds);

  /// The part of [ro] that no list or clip around it cuts off.
  Rect _visible(RenderObject ro) {
    var r = _rectOf(ro).intersect(Offset.zero & _screen);
    for (RenderObject child = ro; child.parent != null; child = child.parent!) {
      final outer = child.parent!, clip = outer.describeApproximatePaintClip(child);
      if (clip != null) r = r.intersect(MatrixUtils.transformRect(outer.getTransformTo(null), clip));
    }
    return r;
  }

  /// False for a page that has another one on top of it.
  bool _onTop(RenderObject ro) {
    if (ro.debugCreator case DebugCreator(:final element)) {
      var route = ModalRoute.of(element);
      while (route != null) {
        if (!route.isCurrent) return false;
        final nav = route.navigator?.context;
        route = nav == null ? null : ModalRoute.of(nav);
      }
    }
    return true;
  }

  /// Rows and columns whose children do not fit, largest first. Asked from the
  /// layout itself: Flutter prints each overflow only once. What lies under a bar
  /// comes last, as nobody sees it there.
  List<Map<String, Object>> _over() {
    final found = <Map<String, Object>>[], covered = <Map<String, Object>>[];
    _walk((ro) {
      if (ro is! RenderBox || !ro.toStringShort().endsWith('OVERFLOWING') || !_onTop(ro)) return;
      var w = -ro.size.width, h = -ro.size.height;
      if (ro is RenderFlex) {
        var main = 0.0, n = 0;
        ro.visitChildren((c) {
          main += ro.direction == Axis.horizontal
              ? (c as RenderBox).size.width
              : (c as RenderBox).size.height;
          n++;
        });
        main += ro.spacing * (n - 1);
        ro.direction == Axis.horizontal ? w += main : h += main;
      } else {
        ro.visitChildren((c) {
          w += (c as RenderBox).size.width;
          h += c.size.height;
        });
      }
      final r = _visible(ro);
      if (r.width <= 0 || r.height <= 0) return;
      final seen = [
        .25,
        .5,
        .75,
      ].any((f) => _hits(Offset(r.left + r.width * f, r.center.dy)).any((t) => _isInside(t, ro)));
      (seen ? found : covered).add({
        'px': double.parse((w > h ? w : h).toStringAsFixed(1)),
        'side': w > h ? 'right' : 'bottom',
        'rect': [r.left.round(), r.top.round(), r.width.round(), r.height.round()],
        'at': _source(ro),
        if (!seen) 'covered': true,
      });
    });
    for (final l in [found, covered]) {
      l.sort((a, b) => (b['px']! as double).compareTo(a['px']! as double));
    }
    final texts = _badTexts();
    return [
      ...found,
      ...texts.where((o) => o['out'] == null),
      ...covered,
      ...texts.where((o) => o['out'] != null),
    ];
  }

  static final _word = RegExp(r'[\p{Script=Latin}\p{Script=Cyrillic}\p{M}]{2,}', unicode: true);

  /// Two things no layout reports: a word broken in the middle because its line
  /// is too short, and a line of text that disappears under the edge of a button. Broken
  /// words are found further down the page too, marked `out`.
  List<Map<String, Object>> _badTexts() {
    final found = <Map<String, Object>>[];
    _walk((ro) {
      if (ro is! RenderParagraph || !ro.hasSize || ro.size.isEmpty) return;
      final text = ro.text.toPlainText();
      if (text.trim().isEmpty || text.length > 4000) return;
      if (!_onTop(ro)) return;
      final seen = _visible(ro), m = ro.getTransformTo(null);
      List<Rect> lines(int from, int to) {
        final all = <Rect>[];
        for (final b in ro.getBoxesForSelection(TextSelection(baseOffset: from, extentOffset: to))) {
          final r = b.toRect();
          if (r.width <= 0) continue;
          final same = all.isNotEmpty && r.top < all.last.center.dy && r.bottom > all.last.center.dy;
          same ? all.last = all.last.expandToInclude(r) : all.add(r);
        }
        return all;
      }

      void add(String kind, String what, Rect tight, {bool out = false}) {
        final r = tight.inflate(4);
        found.add({
          'kind': kind,
          'text': what,
          'rect': [r.left.round(), r.top.round(), r.width.round(), r.height.round()],
          'at': _source(ro),
          if (out) 'out': true,
        });
      }

      final all = lines(0, text.length);
      if (all.length > 1) {
        for (final w in _word.allMatches(text)) {
          final parts = lines(w.start, w.end);
          if (parts.length < 2) continue;
          final r = MatrixUtils.transformRect(m, parts.reduce((a, b) => a.expandToInclude(b)));
          var at = w.start + 1;
          while (lines(w.start, at + 1).length < 2) {
            at++;
          }
          add(
            'split',
            '${text.substring(w.start, at)}/${text.substring(at, w.end)}',
            r,
            out: !r.overlaps(seen),
          );
        }
      }
      if (seen.width <= 0 || seen.height <= 0) return;
      for (final line in all) {
        final r = MatrixUtils.transformRect(m, line);
        final cut = r.bottom - seen.bottom;
        if (cut > r.height * .15 && cut < r.height * .85) {
          // A list that ends in the middle of a line is normal, unless a button
          // starts right there: then it looks as if the button lies on the text.
          final at = Offset(r.left + r.width * .2, seen.bottom + 3);
          if (_buttonOver(ro, at) case final b? when (b.top - seen.bottom).abs() < 3) {
            add('under', _clean(text), r);
            break;
          }
        }
        if (r.intersect(seen).height < r.height * .9) continue;
        final button = [.2, .5, .8]
            .expand(
              (x) => [.25, .75].map((y) => _buttonOver(ro, r.topLeft + Offset(r.width * x, r.height * y))),
            )
            .nonNulls
            .firstOrNull;
        if (button == null) continue;
        bool across(double y) => y > r.top + r.height * .15 && y < r.bottom - r.height * .15;
        if (across(button.top) || across(button.bottom)) {
          add('under', _clean(text), r);
          break;
        }
      }
    });
    return found;
  }

  /// The button that is drawn over [ro] at this point. Bars as wide as the
  /// screen do not count: a list is meant to go under them.
  Rect? _buttonOver(RenderObject ro, Offset at) {
    final hits = _hits(at);
    if (hits.any((t) => _isInside(t, ro))) return null;
    for (RenderObject? t = hits.firstOrNull; t != null; t = t.parent) {
      if (t is! RenderSemanticsGestureHandler || t.onTap == null) continue;
      if (_isInside(ro, t)) return null;
      final r = _rectOf(t);
      return r.width < _screen.width - 8 ? r : null;
    }
    return null;
  }

  /// `file.dart:12` of the nearest widget written in the app.
  String _source(RenderObject ro) {
    if (ro.debugCreator case DebugCreator(:final element)) {
      var at = _created(element);
      if (at == null) {
        element.visitAncestorElements((e) => (at = _created(e)) == null);
      }
      return at ?? '';
    }
    return '';
  }

  String? _created(Element e) {
    final json = e.toDiagnosticsNode().toJsonMap(
      InspectorSerializationDelegate(service: WidgetInspectorService.instance),
    );
    if (json['creationLocation'] case {'file': final String file, 'line': final int line}) {
      if (file.contains('packages/flutter/') || file.contains('/hosted/')) return null;
      return '${file.split('/').last}:$line';
    }
    return null;
  }

  // ---------------------------------------------------------------- what is on screen

  /// Reads the accessibility tree: it already knows names, values and states.
  /// It is switched on only for this moment, so taps stay real touches.
  Future<List<Object>> _items() async {
    final handle = SemanticsBinding.instance.ensureSemantics();
    await _binding.endOfFrame;
    await _binding.endOfFrame;
    final owners = <int, RenderObject>{}, texts = <RenderParagraph>[];
    _walk((ro) {
      final id = ro.debugSemantics?.id;
      if (id != null) owners.putIfAbsent(id, () => ro);
      if (ro is RenderParagraph) texts.add(ro);
    });
    _nodes = [];
    void go(SemanticsNode node) {
      final d = node.getSemanticsData(), ro = owners[node.id];
      // A page under a sheet can stay readable; it still cannot be touched.
      final n = ro == null ? null : _node(d, ro);
      if (n != null && _onTop(ro!)) _nodes.add(n);
      if (!node.mergeAllDescendantsIntoThisNode) {
        node.debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder).forEach(go);
      }
    }

    for (final v in _binding.renderViews) {
      final root = v.owner?.semanticsOwner?.rootSemanticsNode;
      if (root != null) go(root);
    }
    // Texts the tree leaves out are usually covered by a sheet or dialog. Keep
    // them so a tap on one can say what is in the way.
    final known = _nodes.map((n) => n.name).join('\n'), readable = RegExp(r'[\p{L}\p{N}]', unicode: true);
    for (final ro in texts) {
      final t = _clean(ro.text.toPlainText());
      if (readable.hasMatch(t) && !known.contains(t)) _nodes.add(_Node('behind', t, '', ro));
    }
    handle.dispose();
    await _binding.endOfFrame;
    final screen = Offset.zero & _screen;
    return [
      for (final (i, n) in _nodes.indexed)
        {
          'id': i,
          'kind': n.kind,
          'name': n.name,
          if (n.value.isNotEmpty) 'value': n.value,
          if (n.off) 'off': true,
          if (n.on) 'on': true,
          if (!screen.overlaps(_rectOf(n.ro))) 'out': true,
        },
    ];
  }

  _Node? _node(SemanticsData d, RenderObject ro) {
    final f = d.flagsCollection;
    final drags =
        d.hasAction(SemanticsAction.scrollLeft) ||
        d.hasAction(SemanticsAction.scrollUp) ||
        d.hasAction(SemanticsAction.scrollRight) ||
        d.hasAction(SemanticsAction.scrollDown);
    final kind = f.isTextField
        ? 'field'
        : f.isSlider || d.hasAction(SemanticsAction.increase)
        ? 'slider'
        : f.isButton || f.isLink || d.hasAction(SemanticsAction.tap)
        ? 'button'
        : drags && _ownDrag(ro)
        ? 'drag'
        : 'text';
    var name = _clean([d.label, if (d.label.isEmpty) d.tooltip, if (d.label.isEmpty) d.hint].join(' '));
    if (kind == 'text' && !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(name)) return null;
    if (name.isEmpty) name = '?${_source(ro)}';
    if (ro.debugCreator case DebugCreator(
      :final element,
    ) when element.findAncestorWidgetOfExactType<ModalBarrier>() != null) {
      // Flutter names it "Scrim", in the language of the app.
      name = 'outside';
    }
    return _Node(
      kind,
      name,
      _clean(d.value),
      ro,
      off: f.isEnabled == Tristate.isFalse,
      on:
          f.isSelected == Tristate.isTrue ||
          f.isToggled == Tristate.isTrue ||
          f.isChecked == CheckedState.isTrue,
    );
  }

  /// Every list is draggable and has no name; only report the app's own ones.
  bool _ownDrag(RenderObject ro) {
    var own = false;
    if (ro.debugCreator case DebugCreator(:final element)) {
      element.visitAncestorElements((e) {
        own = e.widget is GestureDetector;
        return !own && e.widget is! Scrollable;
      });
    }
    return own;
  }

  static String _clean(String s) => s.replaceAll(RegExp(r'[\s\u00AD\u200B\uFFFC]+'), ' ').trim();

  /// Where to touch item [id], after scrolling it into view.
  Future<Map<String, Object>> _point(int id) async {
    final ro = id < _nodes.length ? _nodes[id].ro : null;
    if (ro == null || !ro.attached) return {'error': 'gone'};
    final screen = Offset.zero & _screen;
    if (!screen.contains(_rectOf(ro).center)) {
      ro.showOnScreen();
      await _settle(800);
      if (!ro.attached) return {'error': 'gone'};
    }
    final r = _rectOf(ro).intersect(screen);
    if (r.width <= 0 || r.height <= 0) return {'error': 'offscreen'};
    for (final (fx, fy) in const [(.5, .5), (.25, .5), (.75, .5), (.5, .25), (.5, .75)]) {
      final at = Offset(r.left + r.width * fx, r.top + r.height * fy);
      if (_hits(at).any((t) => _isInside(t, ro))) {
        return {'x': at.dx, 'y': at.dy, 'w': r.width, 'h': r.height};
      }
    }
    return {'error': 'blocked', 'by': _describe(_hits(r.center).firstOrNull)};
  }

  Iterable<RenderObject> _hits(Offset at) {
    final result = HitTestResult();
    _binding.hitTestInView(result, at, _binding.platformDispatcher.views.first.viewId);
    return result.path.map((e) => e.target).whereType<RenderObject>();
  }

  bool _isInside(RenderObject? ro, RenderObject outer) {
    for (; ro != null; ro = ro.parent) {
      if (ro == outer) return true;
    }
    return false;
  }

  String _describe(RenderObject? ro) {
    if (ro == null) return 'nothing that takes touches';
    for (final n in _nodes) {
      if (n.kind != 'behind' && n.kind != 'text' && _isInside(ro, n.ro)) return '"${n.name}"';
    }
    final at = _source(ro);
    return at.isEmpty ? 'another layer' : 'the layer from $at';
  }

  // ---------------------------------------------------------------- errors

  void _hookErrors() {
    final old = FlutterError.onError;
    FlutterError.onError = (d) {
      // Overflows are reported by [_over], for the page that is open now.
      if (!d.exceptionAsString().contains('overflowed by')) _error(d.exception, d.stack);
      old?.call(d);
    };
    _binding.platformDispatcher.onError = (e, s) {
      _error(e, s);
      return false;
    };
  }

  void _error(Object e, StackTrace? s) {
    // Native plugins have no web side; that is the browser, not the page.
    if (e is MissingPluginException) return;
    final own = '$s'
        .split('\n')
        .where((l) => l.contains('.dart') && !RegExp('dart-sdk|dart:|packages/flutter/').hasMatch(l));
    final at = own.isEmpty ? '' : ' (${_clean(own.first)})';
    _errors.add('${_clean('$e'.split('\n').first)}$at');
  }

  // ---------------------------------------------------------------- talking to the tool

  void _exports() {
    String json(Object? o) => jsonEncode(o);
    JSPromise<JSString> reply(Future<Object?> f) =>
        f.then((v) => json(v).toJS, onError: (Object e) => json({'error': 'crashed', 'by': '$e'}).toJS).toJS;
    _ui = _Exports(
      marker: _marker,
      started: (() => _started).toJS,
      info: (() => json({
        'pages': [
          for (final p in app.pages) {'id': p.id, 'title': p.title},
        ],
        'states': app.states.keys.toList(),
        'speaks': app.setLang != null,
      })).toJS,
      open: ((String p) => reply(_open(_decode(p)))).toJS,
      change: ((String p) => reply(_change(_decode(p)))).toJS,
      settle: (() => reply(_settle())).toJS,
      redraw: (() => reply(_redraw())).toJS,
      unfocus: (() => reply(_unfocus())).toJS,
      items: (() => reply(_items())).toJS,
      point: ((int id) => reply(_point(id))).toJS,
      over: (() => json(_over())).toJS,
      errors: (() {
        final s = json(_errors.toList());
        _errors.clear();
        return s;
      }).toJS,
    );
  }

  Future<void> _redraw() async {
    await _binding.reassembleApplication();
    await _settle(1200);
  }

  Future<void> _unfocus() async {
    if (!_typing) return;
    FocusManager.instance.primaryFocus!.unfocus();
    await _settle();
  }

  /// Whether a text field has the keyboard. Its focus belongs to a widget inside it.
  bool get _typing {
    final at = FocusManager.instance.primaryFocus?.context;
    return at != null &&
        (at.widget is EditableText || at.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  static Map<String, Object?> _decode(String s) => (jsonDecode(s) as Map).cast();

  // ---------------------------------------------------------------- inside the preview page

  /// The preview page around this frame, or empty. Another site could put the app
  /// into a frame as well, and gets no say.
  late final String _page = () {
    if ((_window.parent as JSAny).strictEquals(_window as JSAny).toDart) return '';
    final from = Uri.tryParse(_document.referrer);
    return from != null && from.isScheme('http') && from.host == '127.0.0.1' ? from.origin : '';
  }();
  bool get _inFrame => _page.isNotEmpty;

  void _tellParent(Map<String, Object?> m) => _window.parent.postMessage(jsonEncode(m).toJS, _page);

  void _followParent() {
    final say = _tellParent;
    _window.addEventListener(
      'message',
      ((_MessageEvent e) {
        final text = e.data;
        if (!text.isA<JSString>() || !(e.source).strictEquals(_window.parent as JSAny).toDart) return;
        final m = _decode((text! as JSString).toDart);
        final p = (m['p'] as Map?)?.cast<String, Object?>();
        unawaited(switch (m['do']) {
          'open' => _open(p!).then((_) => say({'did': 'open', 'page': p['page']})),
          'change' => _change(p!),
          _ => _redraw(),
        });
      }).toJS,
    );
    // Keys go to whoever has focus, and that is this frame after a click.
    HardwareKeyboard.instance.addHandler((e) {
      if (e is KeyDownEvent && !_typing) say({'key': e.logicalKey.keyLabel});
      return false;
    });
    var last = '';
    Timer.periodic(const Duration(milliseconds: 600), (_) {
      final now = jsonEncode(_over());
      if (now != last) say({'over': jsonDecode(last = now)});
    });
    say({'did': 'start'});
  }
}

@JS('window')
external _Window get _window;
@JS('document')
external _Document get _document;
@JS('localStorage')
external _Storage get _storage;
@JS('pdeck')
external set _ui(_Exports v);

extension type _Window(JSObject _) implements JSObject {
  external _Window get parent;
  external void postMessage(JSAny? message, String origin);
  external void addEventListener(String type, JSFunction listener);
}
extension type _Document(JSObject _) implements JSObject {
  external String get referrer;
}
extension type _Storage(JSObject _) implements JSObject {
  external void clear();
}
extension type _MessageEvent(JSObject _) implements JSObject {
  external JSAny? get data;
  external JSAny? get source;
}
extension type _Exports._(JSObject _) implements JSObject {
  external factory _Exports({
    String marker,
    JSFunction started,
    JSFunction info,
    JSFunction open,
    JSFunction change,
    JSFunction settle,
    JSFunction redraw,
    JSFunction unfocus,
    JSFunction items,
    JSFunction point,
    JSFunction over,
    JSFunction errors,
  });
}
