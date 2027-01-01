import 'package:flutter/widgets.dart';
// Only this entry uses it, so it stays a dev dependency.
// ignore: depend_on_referenced_packages
import 'package:preview_deck/preview_deck.dart';

import 'main.dart' as app;
import 'words.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  PreviewDeck(
    app: () => app.TeaApp(scrollBehavior: PreviewDeck.scrollBehavior),
    setLang: (lang) => locale.value = lang,
    states: {'member': (v) => app.member.value = v == '1'},
    pages: [
      DeckPage('teas', 'Teas', (context) {}),
      DeckPage(
        'brew',
        'Brewing',
        (context) => app.go(context, app.BrewPage(app.teas.first)),
      ),
      DeckPage('ready', 'Tea is ready', (context) {
        app.showReady(context);
      }),
      DeckPage('shop', 'Shop', (context) {
        app.showShop(context);
      }),
      DeckPage(
        'notes',
        'Notes',
        (context) => app.go(context, const app.NotesPage()),
      ),
      DeckPage(
        'settings',
        'Settings',
        (context) => app.go(context, const app.SettingsPage()),
      ),
    ],
  ).run();
}
