import 'dart:io';

import 'package:preview_deck/src/args.dart';
import 'package:preview_deck/src/config.dart';
import 'package:preview_deck/src/guard.dart';
import 'package:preview_deck/src/shots.dart';
import 'package:test/test.dart';

Matcher says(String s) => throwsA(isA<DeckError>().having((e) => e.message, 'message', contains(s)));

void main() {
  test('one iPhone, one language, normal text unless the config says more', () {
    final p = ProjectConfig.parse('entry: lib/a.dart', '/x/app');
    expect([for (final d in p.devices) d.id], ['iphone']);
    expect(p.texts, [1]);
    expect(p.name, 'app');
    expect(p.port, null);
    expect(ProjectConfig.parse('port: 4420', '/x').port, 4420);
  });

  test('a group switches on all its poses; half folded gets no picture of its own', () {
    final p = ProjectConfig.parse(
      'devices: [iphone, duo, {id: pixel, size: 412x915, safe: [24, 0, 24, 0]}]',
      '/x',
    );
    expect([for (final d in p.devices) d.id], ['iphone', 'duo-closed', 'duo-half', 'duo-open', 'pixel']);
    expect(
      [
        for (final d in p.devices)
          for (final s in d.screens) s.id,
      ],
      ['iphone', 'duo-closed', 'duo-open', 'duo-open-turned', 'pixel'],
    );
  });

  test('a device can be named on the command line without being switched on', () {
    final p = ProjectConfig.parse('', '/x');
    expect(Args(['--device', 'ipad']).devices(p).single.id, 'ipad');
    expect(() => Args(['--device', 'nokia']).devices(p), throwsA(isA<DeckError>()));
  });

  test('only the first language is drawn unless others are asked for', () {
    final p = ProjectConfig.parse('langs: [zh, de, ja]', '/x');
    expect(Args([]).langs(p), ['zh']);
    expect(Args(['--lang', 'de,ja']).langs(p), ['de', 'ja']);
    expect(Args(['--lang', 'all']).langs(p), ['zh', 'de', 'ja']);
  });

  group('before pictures', () {
    late Directory dir;
    late ShotStore store;
    setUp(() => store = ShotStore((dir = Directory.systemTemp.createTempSync('shots')).path));
    tearDown(() => dir.deleteSync(recursive: true));

    Combo page(String p) => Combo(p, ProjectConfig.parse('', '/x').devices.single.screen(), 'en', 1);
    Future<void> put(String p, int look, String commit) =>
        store.put(page(p), [look], const [], commit, (a, b) async => a.single == b.single);
    int? before(String p) {
      final f = File(store.path(page(p).key, before: true));
      return f.existsSync() ? f.readAsBytesSync().single : null;
    }

    test('stay at the state before the first change of a round', () async {
      await put('a', 1, 'c1');
      await put('a', 2, 'c1');
      await put('a', 3, 'c1');
      expect(before('a'), 1);
      expect(store.shots[page('a').key]!['before'], true);
    });
    test('go away when the change is undone', () async {
      await put('a', 1, 'c1');
      await put('a', 2, 'c1');
      await put('a', 1, 'c1');
      expect(before('a'), null);
    });
    test('survive the commit itself and start over with the next change', () async {
      await put('a', 1, 'c1');
      await put('b', 1, 'c1');
      await put('a', 2, 'c1');
      await put('a', 2, 'c2');
      expect(before('a'), 1);
      await put('b', 5, 'c2');
      expect(before('a'), null);
      expect(before('b'), 1);
    });
  });

  test('check follows imports, exports, parts and both sides of a condition', () {
    final dir = Directory.systemTemp.createTempSync('guard');
    addTearDown(() => dir.deleteSync(recursive: true));
    void file(String path, String text) => File('${dir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    file(
      '.dart_tool/package_config.json',
      '{"pubCache":"file:///cache","packages":[{"name":"app","rootUri":"../","packageUri":"lib/"},'
          '{"name":"ui","rootUri":"../packages/ui","packageUri":"lib/"},'
          '{"name":"yaml","rootUri":"file:///cache/yaml","packageUri":"lib/"}]}',
    );
    file('lib/main.dart', "import 'a/b.dart';\nimport 'package:app/c.dart' if (dart.library.js) 'd.dart';");
    file('lib/a/b.dart', "export '../e.dart';");
    file('lib/c.dart', '');
    file('lib/d.dart', '');
    file('lib/e.dart', '');
    file('packages/ui/lib/ui.dart', "export 'src/x.dart';");
    file('packages/ui/lib/src/x.dart', '');
    file('lib/main_preview.dart', "import 'web_preview/preview_deck.dart';");
    final p = ProjectConfig.parse('entry: lib/main_preview.dart', dir.path);
    expect(checkRelease(p), contains('reaches 5 files'));
    expect(() => checkRelease(p, ['lib/main_prod.dart']), says('There is no lib/main_prod.dart'));
    file('lib/main_prod.dart', "import 'package:ui/ui.dart'; import 'package:yaml/yaml.dart';");
    expect(checkRelease(p, ['lib/main_prod.dart']), contains('reaches 4 files'));
    file('packages/ui/lib/src/x.dart', "import 'package:preview_deck/preview_deck.dart';");
    expect(
      () => checkRelease(p, ['lib/main_prod.dart']),
      says('packages/ui/lib/src/x.dart -> package:preview_deck/preview_deck.dart'),
    );
    expect(checkRelease(p), contains('reaches 5 files'));
    file('lib/e.dart', "import 'main_preview.dart';");
    expect(() => checkRelease(p), says('lib/main.dart -> lib/a/b.dart -> lib/e.dart'));
  });

  test('init writes an entry for the widget that main.dart runs', () {
    final dir = Directory.systemTemp.createTempSync('init');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/pubspec.yaml').writeAsStringSync('dev_dependencies:\n  preview_deck: any\n');
    Directory('${dir.path}/lib').createSync();
    final main = File('${dir.path}/lib/main.dart')..writeAsStringSync('void main() => runApp(const Shop());');
    final entry = File('${dir.path}/lib/main_preview.dart');
    expect(initApp(dir.path, ''), endsWith('Next: `pdeck up`.'));
    expect(entry.readAsStringSync(), contains('app: () => const app.Shop(),'));
    expect(entry.readAsStringSync(), startsWith("import 'package:flutter/widgets.dart';"));
    entry.deleteSync();
    File('${dir.path}/preview_deck.yaml').deleteSync();
    main.writeAsStringSync("import 'package:material_ui/material_ui.dart';\nvoid main() => runApp(Shop());");
    initApp(dir.path, '');
    expect(entry.readAsStringSync(), startsWith("import 'package:material_ui/material_ui.dart';"));
    expect(entry.readAsStringSync(), contains('app: () => app.Shop(),'));
    entry.deleteSync();
    File('${dir.path}/preview_deck.yaml').deleteSync();
    main.writeAsStringSync('void main() => runApp(Shop(api: api));');
    expect(initApp(dir.path, ''), contains('TODO'));
    expect(entry.readAsStringSync(), contains('// TODO'));
  });

  test('check finds every way in, and does not call the unknown clean', () {
    final dir = Directory(Directory.systemTemp.createTempSync('check').resolveSymbolicLinksSync());
    addTearDown(() => dir.deleteSync(recursive: true));
    final app = '${dir.path}/apps/one';
    void write(String path, String text) => File('${dir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    // A workspace: the list of packages is above the app. One package has an absolute path.
    write(
      '.dart_tool/package_config.json',
      '{"pubCache": "file:///cache", "packages": ['
          '{"name": "one", "rootUri": "../apps/one", "packageUri": "lib/"},'
          '{"name": "far", "rootUri": "file://${dir.path}/far", "packageUri": "lib/"},'
          '{"name": "web", "rootUri": "file:///cache/hosted/web-1.0.0", "packageUri": "lib/"}]}',
    );
    write('apps/one/lib/main_preview.dart', '');
    write('far/lib/far.dart', '');
    final p = ProjectConfig.parse('', app);

    write('apps/one/lib/main.dart', "import 'package:web/web.dart';\nimport 'package:far/far.dart';");
    expect(checkRelease(p), contains('reaches 3 files'));
    // A package may be called like a library of Dart.
    write('apps/one/lib/main.dart', "import 'dart:far';\nimport 'package:gone/gone.dart';");
    expect(() => checkRelease(p), says('uses package:gone/gone.dart, which is not there'));
    write('apps/one/lib/main.dart', "import 'dart:far';");
    expect(checkRelease(p), contains('reaches 2 files'));
    expect(() => checkRelease(ProjectConfig.parse('', '${dir.path}/apps/two')), says('flutter pub get'));
    write('apps/one/lib/main.dart', "import '/main_preview.dart';");
    expect(() => checkRelease(p), says('lib/main.dart -> lib/main_preview.dart'));
    write('apps/one/lib/main.dart', "import 'package:far/far.dart';");
    write('far/lib/far.dart', "import'package:one/main_preview.dart';");
    expect(() => checkRelease(p), says('far.dart -> lib/main_preview.dart'));

    write(
      'apps/one/lib/main.dart',
      "/* import 'a.dart'; */\n// import 'b.dart';\nfinal t = '''\nimport 'c.dart';\n''';\nfinal l = [\n  part('x', 'y'),\n];",
    );
    expect(checkRelease(p), contains('reaches 1 files'));
    write('apps/one/lib/main.dart', "import /* why */ 'routes.g.dart' // soon;\n;");
    expect(() => checkRelease(p), says('routes.g.dart, which is not there'));
    write('apps/one/lib/routes.g.dart', "const _marker = 'preview_deck.bridge';");
    expect(() => checkRelease(p), says('lib/main.dart -> lib/routes.g.dart'));
  });

  test('sync writes only its own file, inside the app', () {
    final dir = Directory(Directory.systemTemp.createTempSync('sync').resolveSymbolicLinksSync());
    addTearDown(() => dir.deleteSync(recursive: true));
    final original = (File('${dir.path}/original.dart')..writeAsStringSync('// bridge')).path;
    String sync(String to) => syncBridge(ProjectConfig.parse('bridge: $to', '${dir.path}/app'), original);
    expect(() => sync('../out.dart'), says('inside the app'));
    expect(() => sync('.profile'), says('inside the app'));
    expect(sync('lib/b.dart'), startsWith('Copied'));
    expect(sync('lib/b.dart'), contains('up to date'));
    final own = File('${dir.path}/app/lib/own.dart')..writeAsStringSync('mine');
    expect(() => sync('lib/own.dart'), says('not replaced'));
    expect(own.readAsStringSync(), 'mine');
  });

  test('a config of the wrong shape says which key and what it wants', () {
    expect(() => ProjectConfig.parse('langs: en', '/x'), says('`langs: [en, de]`'));
    expect(() => ProjectConfig.parse('text: [big]', '/x'), says('`text` wants numbers'));
    expect(() => ProjectConfig.parse('port: high', '/x'), says('`port: 4420`'));
    expect(() => ProjectConfig.parse('flutter_args: [--, x]', '/x'), says('not allowed'));
    expect(() => MachineConfig.parse('nice: very'), says('`nice: 19`'));
  });

  test('a language the app does not have is an error, not a picture with the wrong label', () {
    final p = ProjectConfig.parse('langs: [en, de]', '/x');
    expect(Args(['--lang', 'de']).langs(p), ['de']);
    expect(Args(['--lang', 'all']).langs(p), ['en', 'de']);
    expect(() => Args(['--lang', 'de,fr']).langs(p), says('No language "fr"'));
  });

  test('a page id may look like a route', () {
    final dir = Directory.systemTemp.createTempSync('shots');
    addTearDown(() => dir.deleteSync(recursive: true));
    final a = ShotStore(dir.path);
    expect(File(a.path('settings/profile.en')).parent.path, dir.path);
    expect(a.path('a/b'), isNot(a.path('a%2Fb')));
    expect(File(a.file('../../etc/x.webp')).parent.path, dir.path);
  });
}
