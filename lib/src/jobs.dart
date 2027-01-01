import 'dart:async';

import 'shots.dart';

/// Who is waiting for pictures, the most urgent first.
enum For { view, command, rest }

/// Some pictures to take for one of them.
class Job {
  Job(this.who, Iterable<Combo> combos) : todo = [...combos], of = combos.length;

  final For who;
  final List<Combo> todo;
  final int of;
  final asked = DateTime.now().millisecondsSinceEpoch;
  final bad = <String>[];
  final _end = Completer<List<String>>();

  int get done => of - todo.length;

  /// What went wrong, one line each, once all is done.
  Future<List<String>> get end => _end.future;
}

/// What is left to draw. Who looks at a page goes first, and only for what is
/// in view now: looking at something else drops what was asked for before.
class Jobs {
  final _all = <Job>[];

  bool get isEmpty => _all.isEmpty;

  /// The job that is next in line.
  Job? get now => _all.isEmpty ? null : _all.reduce((a, b) => b.who.index < a.who.index ? b : a);

  Job add(Job j) {
    if (j.who != For.command) drop(j.who);
    _all.add(j);
    if (j.todo.isEmpty) finish(j);
    return j;
  }

  void drop(For who) => [
    for (final j in _all)
      if (j.who == who) j,
  ].forEach(finish);

  void finish(Job j) {
    _all.remove(j);
    if (!j._end.isCompleted) j._end.complete(j.bad);
  }

  /// Nothing can be drawn at all, for instance because the app does not compile.
  void fail(Object why) {
    for (final j in _all) {
      // Nobody may be listening, and that is fine.
      j.end.ignore();
      if (!j._end.isCompleted) j._end.completeError(why);
    }
    _all.clear();
  }
}
