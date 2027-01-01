# preview_deck

See every page of a Flutter app at once, click through one live device, and let
coding agents use the same pages by button name.

- **People** open one local address. *Overview* shows a picture of every page
  and circles what does not fit. *Languages* puts one page in every language
  side by side. *Use* runs the real app in a device frame.
- **Agents** run `pdeck`. It answers in a few lines of text instead of
  screenshots, and says so when a button is covered or not there.

It runs your app's web debug build in a browser without a window. No simulator.

## Commands

```sh
pdeck up                          # compile and start; prints the address and the page ids
pdeck open paywall --lang de      # fresh start on that page, then lists what is on screen
pdeck tap "See all plans"         # part of a name is enough; prints what changed
pdeck type "Image URL" "https://…"
pdeck drag "Strength" -60
pdeck see                         # [button] <field: value> {slider: value} text
pdeck lang                        # the languages there are
pdeck lang de                     # the open page in German, state kept
pdeck reload                      # show edited code, page and state kept
pdeck sheet                       # pictures of all pages in one file, plus what does not fit
pdeck sheet --lang de             # the same in German
pdeck sheet paywall --lang all    # one page in every language, side by side
pdeck sheet paywall --device all  # one page on every device, including ones not switched on
pdeck sheet --device all          # everything; a few minutes, one picture takes 1 to 7 s
pdeck down
```

`open` also takes `--device ipad`, `--rotate`, `--text 1.5` and `--set name=value`.
What you leave out goes back to the default, the language too. The first line of
the answer says what you got. Long waits say what they wait for.

Without `--lang`, everything uses the first language in `preview_deck.yaml`.
`pdeck sheet --lang all` takes every page in every language: 18 pages in 8
languages are 144 pictures and take about 5 minutes.

On the page, pictures are taken when you look at them: switch to a language and
only the missing ones are drawn, in the order you see them. A button takes all
the others, with the time it needs, and can be stopped. The small red number on
a language counts its pages with a fault; `✓` means every page was looked at and
none was found. Text you can scroll to is no fault, and text shortened with `…`
is not looked for.

`--device all` takes tablets and unfolded phones both ways round. Half folded is
left out, as it has the same size as unfolded. `sheet` ends with what it looked at
and exits with 1 when a picture could not be taken.

The *Copy for agent* button on the page gives the `open` line for what you see.

Controls without an accessibility name are listed by where they are written,
such as `[?dial.dart:147]`, and can be used by that name. `✓` and `(off)` appear
when the control tells its state to screen readers. `[outside]` is the area
around a sheet or dialog; tapping it closes them.

## Set up an app

The app needs web support (a `web/` folder) and a `GlobalKey` on its navigator.

1. In the app folder, run `pdeck init`. It writes `preview_deck.yaml`.
2. Write `lib/main_preview.dart`, or add this to the web entry you already have:

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Fakes for what the web does not have: payments, camera, files.
  await PreviewDeck(
    navigatorKey: navigatorKey,
    app: () => ProviderScope(overrides: fakes, child: const MyApp()),
    prepare: () async => skipOnboarding(),       // before every fresh start
    setLang: (lang) => setLocale(lang),          // throw on a language you do not have
    states: {'pro': (v) => setPro(v == '1')},    // --set pro=1
    pages: [
      DeckPage('home', 'Home', (context) {}),
      DeckPage('paywall', 'Paywall', (context) { showPaywall(context); }),
      DeckPage('editor', 'Editor', (context) => loadSample(), wait: true),
    ],
  ).run();
}
```

3. Give `PreviewDeck.scrollBehavior` to your `MaterialApp`, so a mouse can drag lists.
4. `pdeck up`.

Good to know:

- `app` is called again for every fresh start, so create routers inside it, or
  reset a global one in `prepare`. Static variables survive a fresh start in the
  preview page and in `sheet`; `pdeck open` always loads the page anew.
- `wait: true` holds the picture until your future completes. Use it for pages
  that load something, not for sheets, whose futures complete when they close.
- An app that cannot depend on this package yet can carry a copy of the one file
  it needs: keep the `bridge:` line that `pdeck init` writes, and run `pdeck sync`
  after updating the tool.

### preview_deck.yaml

```yaml
name: My App
entry: lib/main_preview.dart
devices:
  - iphone            # the only one on unless you add more
  # - iphone-se
  # - ipad
  # - duo             # closed, half and open
  # - {id: pixel, name: Pixel, size: 412x915, safe: [24, 0, 24, 0]}
langs: [en]           # the first one is the default; [en, de, ja] adds a switch
text: [1]             # [1, 1.5] adds large text
# port: 4420          # keeps the address the same when you preview several apps
```

What is not listed is not shown, not drawn and costs no time. Any device can
still be named on the command line.

## Keep it out of releases

Nothing reachable from `lib/main.dart` may import the preview entry.
`pdeck check` follows the imports and fails with the chain if something does;
`pdeck check build/web` also searches built files. In release builds the bridge
is switched off as well.

## Your computer

Optional, in `~/.config/preview_deck.yaml`:

```yaml
chrome: /path/to/a/chromium   # found by itself when it is Chrome, Edge or Chromium
flutter: fvm flutter
nice: 19                      # compile in the background
min_free_gb: 3                # refuse to start below this (macOS)
idle_minutes: 30              # then the compiler stops; the pictures stay up
quit_hours: 24                # then everything stops
build_gate: my-queue hold     # prints a line when it is our turn, ends when its stdin closes
```

With the page open it takes about 2 GB: compiler 1 GB, browser page 0.7 GB.

## What it does not do

- Android: pages run with iOS behaviour and spacing, on any device.
- Real phones. Shaders, blur, system fonts and speed can look different there.
- Tell the app about the fold. *Half* draws the crease, nothing moves.
- Find text that is cut off with an ellipsis. Reported are rows and columns that
  overflow, Latin and Cyrillic words broken in the middle, and lines of text with
  the edge of a button across them.
- Run without macOS: written for Linux too, but only macOS has been tried.

Installing from source: `tool/install.sh` compiles `pdeck` to `~/.local/bin`.
