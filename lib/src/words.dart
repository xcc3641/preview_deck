import 'dart:math' as math;

import 'config.dart';

/// One thing on screen, as the app reported it.
class Item {
  const Item(
    this.id,
    this.kind,
    this.name, {
    this.value = '',
    this.off = false,
    this.on = false,
    this.out = false,
  });

  factory Item.fromJson(Map<Object?, Object?> m) => Item(
    m['id']! as int,
    m['kind']! as String,
    m['name']! as String,
    value: m['value'] as String? ?? '',
    off: m['off'] == true,
    on: m['on'] == true,
    out: m['out'] == true,
  );

  final int id;
  final String kind, name, value;
  final bool off, on, out;

  bool get behind => kind == 'behind';
}

const _long = 100;
String _short(String s) => s.length > _long ? '${s.substring(0, _long)}…' : s;

/// `[button]` `<field: value>` `{slider: value}`, plain text as is.
String show(Item i) {
  final name = _short(i.name), value = i.value.isEmpty ? '' : ': ${_short(i.value)}';
  final mark = '${i.on ? ' ✓' : ''}${i.off ? ' (off)' : ''}';
  return switch (i.kind) {
    'button' => '[$name$value$mark]',
    'field' => '<$name$value$mark>',
    'slider' || 'drag' => '{$name$value$mark}',
    _ => '$name$value$mark',
  };
}

/// Everything on screen in reading order; texts in a row share a line.
String describe(List<Item> items) {
  final seen = <String, int>{}, lines = <String>[], outside = <String>[];
  var text = <String>[], last = '';
  void flush() {
    if (text.isNotEmpty) lines.add(text.join(' | '));
    text = [];
  }

  for (final i in items.where((i) => !i.behind)) {
    if (i.kind == 'text' && i.name == last) continue;
    last = i.name;
    final n = seen.update(i.name, (n) => n + 1, ifAbsent: () => 1);
    final s = '${show(i)}${n > 1 && i.kind != 'text' ? '#$n' : ''}';
    if (i.out) {
      outside.add(s);
    } else if (i.kind == 'text') {
      text.add(s);
    } else {
      flush();
      lines.add(s);
    }
  }
  flush();
  if (outside.isNotEmpty) lines.add('Off screen, tap scrolls there: ${outside.join(' ')}');
  return lines.join('\n');
}

/// One thing the app found wrong on a page, see `_over` in the bridge.
String wrong(Map<Object?, Object?> o) => switch (o['kind']) {
  'split' => 'Broken in the middle${o['out'] == true ? ', off screen' : ''}: "${o['text']}", ${o['at']}',
  'under' => 'Under a button: "${_short('${o['text']}')}", ${o['at']}',
  _ => 'Does not fit: ${_px(o)} too much at the ${o['side']}, ${o['at']}',
};

/// Whole pixels: a fraction of one is never what matters.
String _px(Map<Object?, Object?> o) => '${math.max(1, (o['px']! as num).round())} px';

/// The same in two words, for below a picture.
String mark(Map<Object?, Object?> o) => switch (o['kind']) {
  'split' => 'cut word',
  'under' => 'covered',
  _ => _px(o),
};

/// What an action did to the screen.
String difference(List<Item> before, List<Item> after) {
  final a = before.where((i) => !i.behind).map(show).toList(),
      b = after.where((i) => !i.behind).map(show).toList();
  final gone = [...a], came = <String>[];
  for (final s in b) {
    if (!gone.remove(s)) came.add(s);
  }
  if (gone.isEmpty && came.isEmpty) return 'No name or text changed.';
  if (came.length > 14 || (came.length > 6 && gone.length > b.length ~/ 2)) {
    return 'The screen is now:\n${describe(after)}';
  }
  return [
    for (final s in came) '+ $s',
    if (gone.length <= 6)
      for (final s in gone) '- $s'
    else
      '- ${gone.length} things',
  ].join('\n');
}

String _plain(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').replaceAll('…', '').trim();

/// Finds the item a person means by [wanted]; `name#2` is the second one.
/// Throws with the choices when it is not clear.
Item pick(List<Item> items, String wanted, {Set<String> kinds = const {}}) {
  final m = RegExp(r'^(.*)#(\d+)$').firstMatch(wanted);
  final name = _plain(m?[1] ?? wanted), nth = int.tryParse(m?[2] ?? '');
  if (name.isEmpty) throw const DeckError('Name the thing to use, as `pdeck see` shows it.');
  var found = <Item>[];
  for (final test in <bool Function(String)>[
    (s) => s == name,
    (s) => s.startsWith(name),
    (s) => s.contains(name),
  ]) {
    found = items.where((i) => test(_plain(i.name))).toList();
    if (found.isNotEmpty) break;
  }
  final top = found.where((i) => !i.behind).toList();
  if (top.isNotEmpty) found = top;
  // "Save" the button, not "Save" the headline.
  final fitting = found.where((i) => kinds.isEmpty ? i.kind != 'text' : kinds.contains(i.kind)).toList();
  if (fitting.isNotEmpty) found = fitting;
  if (found.isEmpty) {
    final near = items.where((i) => !i.behind && (kinds.isEmpty ? i.kind != 'text' : kinds.contains(i.kind)));
    throw DeckError(
      'Not found: "$wanted". On screen: ${near.isEmpty ? 'nothing to touch' : near.map(show).join(' ')}',
    );
  }
  if (nth != null) {
    if (nth < 1 || nth > found.length) throw DeckError('There are only ${found.length} of "${m![1]}".');
    return found[nth - 1];
  }
  if (found.length > 1) {
    throw DeckError(
      '"$wanted" fits ${found.length} things: ${[for (final (n, i) in found.indexed) '${show(i)} = "$wanted#${n + 1}"'].join(', ')}',
    );
  }
  return found.single;
}
