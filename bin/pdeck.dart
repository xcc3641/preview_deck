import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:preview_deck/src/cli.dart';

/// Set when compiled to a single file, where package paths are gone.
const _root = String.fromEnvironment('PREVIEW_DECK_ROOT');

Future<void> main(List<String> argv) => runZonedGuarded(() => _main(argv), (e, s) {
  if (e is! FileSystemException) throw e;
  exit(0);
})!;

Future<void> _main(List<String> argv) async {
  var root = _root;
  if (root.isEmpty) {
    final lib = await Isolate.resolvePackageUri(Uri.parse('package:preview_deck/preview_deck.dart'));
    root = File.fromUri(lib!).parent.parent.path;
  }
  final self = File(_root.isEmpty ? '$root/pubspec.yaml' : Platform.resolvedExecutable);
  exitCode = await runCli(
    argv,
    build: '${self.lastModifiedSync().millisecondsSinceEpoch}',
    packageRoot: root,
  );
  await stdout.flush().catchError((_) {});
  exit(exitCode);
}
