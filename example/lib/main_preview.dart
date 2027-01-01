import 'package:flutter/widgets.dart';
// A tool for this entry only, so it stays a dev dependency.
// ignore: depend_on_referenced_packages
import 'package:preview_deck/preview_deck.dart';

import 'main.dart' as app;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  PreviewDeck(
    navigatorKey: app.navigatorKey,
    app: () => app.TeaApp(scrollBehavior: PreviewDeck.scrollBehavior),
    setLang: (lang) => app.locale.value = lang,
    states: {'member': (v) => app.member.value = v == '1'},
    pages: [
      DeckPage('teas', 'Teas', (_) {}),
      DeckPage('brew', 'Brewing', (context) {
        Navigator.push(
          context,
          PageRouteBuilder<void>(
            pageBuilder: (_, _, _) =>
                const app.BrewPage(name: 'Sencha', minutes: 2),
          ),
        );
      }),
      DeckPage('shop', 'Shop', (context) {
        app.showShop(context);
      }),
    ],
  ).run();
}
