import 'dart:io';

import 'package:preview_deck/src/args.dart';
import 'package:preview_deck/src/config.dart';
import 'package:preview_deck/src/guard.dart';
import 'package:preview_deck/src/shots.dart';
import 'package:test/test.dart';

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
      '{"packages":[{"name":"app","rootUri":"../","packageUri":"lib/"},'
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
    Matcher says(String s) => throwsA(isA<DeckError>().having((e) => e.message, 'message', contains(s)));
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
    entry.deleteSync();
    File('${dir.path}/preview_deck.yaml').deleteSync();
    main.writeAsStringSync('void main() => runApp(Shop(api: api));');
    expect(initApp(dir.path, ''), contains('TODO'));
    expect(entry.readAsStringSync(), contains('// TODO'));
  });
}
