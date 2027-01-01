import 'package:preview_deck/src/config.dart';
import 'package:preview_deck/src/jobs.dart';
import 'package:preview_deck/src/shots.dart';
import 'package:test/test.dart';

void main() {
  final screen = ProjectConfig.parse('', '/x').devices.first.screen();
  List<Combo> some(String lang, int n) => [for (var i = 0; i < n; i++) Combo('p$i', screen, lang, 1)];

  test('what is being looked at goes before a command, and all the rest comes last', () {
    final jobs = Jobs()
      ..add(Job(For.rest, some('ru', 3)))
      ..add(Job(For.command, some('en', 1)));
    expect(jobs.now!.who, For.command);
    final view = jobs.add(Job(For.view, some('de', 2)));
    expect(jobs.now, view);
    jobs.finish(view);
    jobs.finish(jobs.now!);
    expect(jobs.now!.who, For.rest);
  });

  test('looking at another language drops the one before, not what was ordered', () async {
    final jobs = Jobs(), all = jobs.add(Job(For.rest, some('ru', 3)));
    final de = jobs.add(Job(For.view, some('de', 2)));
    jobs.add(Job(For.view, some('ja', 2)));
    expect(await de.end, isEmpty);
    expect(jobs.now!.todo.first.lang, 'ja');
    jobs.drop(For.view);
    expect(jobs.now, all);
  });

  test('a job without pictures is done at once', () async {
    final jobs = Jobs();
    expect(await jobs.add(Job(For.view, const [])).end, isEmpty);
    expect(jobs.isEmpty, true);
  });

  test('when nothing can be drawn everybody waiting hears why', () {
    final jobs = Jobs(), j = jobs.add(Job(For.command, some('en', 1)));
    expect(j.end, throwsA('no'));
    jobs.fail('no');
    expect(jobs.isEmpty, true);
  });
}
