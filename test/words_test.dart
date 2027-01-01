import 'package:preview_deck/src/args.dart';
import 'package:preview_deck/src/config.dart';
import 'package:preview_deck/src/words.dart';
import 'package:test/test.dart';

const _save = Item(0, 'text', 'Save'), _saveButton = Item(1, 'button', 'Save');
const _first = Item(2, 'button', 'Buy now'), _second = Item(3, 'button', 'Buy now');
const _hidden = Item(4, 'behind', 'Settings');
final _all = [_save, _saveButton, _first, _second, _hidden];

Matcher _says(String part) => throwsA(isA<DeckError>().having((e) => e.message, 'message', contains(part)));

void main() {
  group('pick', () {
    test('prefers what can be touched over a text with the same name', () {
      expect(pick(_all, 'save'), _saveButton);
    });
    test('accepts part of a name, and the shortened form from `see`', () {
      expect(pick([const Item(0, 'button', 'Alle Tarife ansehen')], 'alle tarife…').id, 0);
    });
    test('an exact name wins over a longer one', () {
      const items = [Item(0, 'button', 'Save as'), Item(1, 'button', 'Save')];
      expect(pick(items, 'Save').id, 1);
    });
    test('asks which one when two fit, and takes #n', () {
      expect(() => pick(_all, 'buy now'), _says('fits 2 things'));
      expect(pick(_all, 'buy now#2'), _second);
      expect(() => pick(_all, 'buy now#3'), _says('only 2'));
    });
    test('says what is there when nothing fits', () {
      expect(() => pick(_all, 'Export'), _says('Not found: "Export". On screen: [Save] [Buy now]'));
    });
    test('still finds covered things, so the caller can say what covers them', () {
      expect(pick(_all, 'settings'), _hidden);
    });
  });

  test('describe joins texts, numbers repeats and leaves covered things out', () {
    expect(
      describe([const Item(5, 'text', 'Plan'), ..._all]),
      'Plan | Save\n[Save]#2\n[Buy now]\n[Buy now]#2',
    );
  });

  test('wrong names the fault, the words and the place', () {
    const cut = {'kind': 'split', 'text': 'Wasserzeichen', 'at': 'table.dart:12', 'out': true};
    expect(wrong(cut), 'Broken in the middle, off screen: "Wasserzeichen", table.dart:12');
    expect(mark(cut), 'cut word');
    const over = {'px': 3.0, 'side': 'right', 'at': 'bar.dart:4'};
    expect(wrong(over), 'Does not fit: 3.0 px too much at the right, bar.dart:4');
    expect(mark(over), '3.0 px');
  });

  test('difference tells changes only', () {
    expect(difference(_all, _all), 'No name or text changed.');
    const before = [Item(0, 'slider', 'Strength', value: '55%')];
    const after = [Item(0, 'slider', 'Strength', value: '65%')];
    expect(difference(before, after), '+ {Strength: 65%}\n- {Strength: 55%}');
  });

  group('Args', () {
    test('keeps negative numbers as words and splits lists', () {
      final a = Args(['dial', '-80', '--lang', 'zh,de', '--text=1.5', '--rotate', '--set', 'pro=1']);
      expect(a.words, ['dial', '-80']);
      expect(a.values['lang'], ['zh', 'de']);
      expect(a.texts([1]), [1.5]);
      expect(a.on, {'rotate'});
      expect(a.set, {'pro': '1'});
    });
    test('refuses what it does not know', () {
      expect(() => Args(['--langs', 'de']), _says('Unknown option --langs'));
      expect(() => Args(['--lang']), _says('needs a value'));
    });
  });
}
