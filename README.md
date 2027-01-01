# preview_deck

See every page of your Flutter app at once, in every language, without a
simulator. For Flutter developers, and for the coding agents that work with them.

![Overview: six pages of the example app in German, one marked because its text does not fit](doc/overview.webp)

![Languages: one page in English, German, French and Japanese, the German one marked](doc/languages.webp)

- **You** open one local address. *Overview* shows a picture of every page and
  circles what does not fit. *Languages* puts one page in every language side by
  side. *Use* runs the real app in a device frame. Click a picture to see it
  large; `?` lists the keys.
- **An agent** runs `pdeck`. It opens pages and taps buttons by name, and gets a
  few lines of text back instead of screenshots.

Your app runs as a web debug build in a Chrome without a window.

## Install

You need macOS, Chrome (or Edge, Chromium) and Flutter 3.38 or newer. Your app
must compile for the web; if it has no `web` folder, run
`flutter create --platforms web .` first.

In your app's folder:

```sh
flutter pub add --dev preview_deck
dart pub global activate preview_deck
pdeck init
pdeck up
```

`pdeck: command not found`? Add `$HOME/.pub-cache/bin` to your `PATH`.

`pdeck up` prints an address, usually `http://127.0.0.1:4410/`. Open it.
If `pdeck init` could not tell which widget your app starts with, it says so and
leaves a `TODO` in `lib/main_preview.dart`.

## Three minutes

**1. Add a page.** `pdeck init` wrote `lib/main_preview.dart` with your start
page in it. Import your other pages there and give each a line:

```dart
pages: [
  DeckPage('home', 'Home', (context) {}),
  DeckPage('settings', 'Settings', (context) {
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
  }),
],
```

With a router, go there instead, and let every page start from the first route:

```dart
prepare: () async => router.go('/'),
pages: [
  DeckPage('home', 'Home', (context) {}),
  DeckPage('settings', 'Settings', (context) => context.go('/settings')),
],
```

**2. Show it.** Run `pdeck reload` after every edit. It keeps the page that is
open and what you did there. After a change to `lib/main_preview.dart` it starts
the app over.

**3. Use it.** Click through the app under *Use*, or from the terminal:

```sh
pdeck open settings
pdeck tap "Sound"        # part of a name is enough
```

The terminal has a page of its own; it does not see what you click in the browser.

**4. See everything.** *Overview* on the page, or `pdeck sheet` for one picture
file and a list of what does not fit.

**5. Add languages.** List them in `preview_deck.yaml`, and tell the tool how your
app switches:

```yaml
langs: [en, de, ja]      # the first one is the default
```

```dart
PreviewDeck(
  setLang: (lang) => myLocale.value = Locale(lang),
  ...
```

Then `pdeck reload`. Only `entry`, `port` and `flutter_args` need `pdeck down` and
`pdeck up`.

The [example](example) is a small app with six pages and four languages, set up
this way.

## For agents

Put this into your `AGENTS.md` or `CLAUDE.md`:

```md
To see or use the app's interface, run `pdeck`, not a simulator. `pdeck up`, then
`pdeck open <page>`, `pdeck tap "<name>"`; after an edit `pdeck reload`; all pages
with `pdeck sheet`, one page in all languages with `pdeck sheet <page> --lang all`.
It answers in text. Use `pdeck shot` for what text cannot say. `pdeck` alone lists
all commands.
```

A session looks like this:

```console
$ pdeck open brew --lang de
Brewing (brew) on iphone 402x874, de
[Back]
Sencha | 2 Min.
{Ziehzeit: 11%}
<Notiz>
[Timer starten]
$ pdeck tap "starten"
Tapped [Timer starten]. + Dein Tee ist fertig
+ Nimm die Blätter jetzt heraus, sonst wird er bitter.
+ [Noch eine Minute]
+ [Fertig]
...
$ pdeck sheet shop --lang all
4 pictures in 5 s, all in one: …/sheet.png
Looked at iphone; en, de, fr, ja; text 1. Does not fit:
  shop on iphone, de, text 1: Does not fit: 10 px too much at the right, main.dart:191
```

`[button]`, `<field: value>`, `{slider: value}`, the rest is text. Tapping a button
that is covered or gone is an error, not a silent miss. Controls without an
accessibility name are listed by where they are written, such as
`[?dial.dart:147]`, and can be used by that name.

## Commands

| | |
|---|---|
| `pdeck up` | compile and start; prints the address and the page ids |
| `pdeck open <page>` | fresh start on that page. Also takes `--device ipad`, `--rotate`, `--lang de`, `--text 1.5`, `--set name=value`; what you leave out is the default |
| `pdeck see` | what is on screen |
| `pdeck tap "<name>"` | `"<name>#2"` is the second one of that name |
| `pdeck type "<field>" "<text>"` | replaces what the field holds |
| `pdeck drag "<name>" <dx> [<dy>]` | |
| `pdeck scroll <dy>` | `400` goes down the page |
| `pdeck lang [de]` | the open page in another language, state kept |
| `pdeck reload [--full]` | show changed code; `--full` starts the app over, for new pages that are not listed in the entry itself |
| `pdeck shot [file.png]` | picture of the open page |
| `pdeck sheet [page ...]` | pictures of all pages. `--lang all` and `--device all` compare. Also lists errors; exits with 1 when a picture could not be taken |
| `pdeck status`, `pdeck down` | |
| `pdeck check` | see [Keep it out of releases](#keep-it-out-of-releases) |

## The app's side

Everything `PreviewDeck` takes:

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Put fakes here for what the web does not have: payments, camera, files.
  await PreviewDeck(
    app: () => const MyApp(),                    // the whole app, providers included
    pages: [
      DeckPage('home', 'Home', (context) {}),
      DeckPage('paywall', 'Paywall', (context) { showPaywall(context); }),
      DeckPage('editor', 'Editor', (context) => loadSample(), wait: true),
    ],
    prepare: () async => skipOnboarding(),       // before every fresh start
    setLang: (lang) => setLocale(lang),
    states: {'pro': (v) => setPro(v == '1')},    // --set pro=1
    navigatorKey: navigatorKey,                  // only if it is not the first navigator
  ).run();
}
```

- `app` is called again for every fresh start, so create routers inside it, or
  reset a global one in `prepare`. Static variables survive a fresh start in the
  page and in `sheet`; `pdeck open` always loads the page anew.
- `wait: true` holds the picture until your future completes. Use it for pages
  that load something, not for sheets, whose futures complete when they close.
- Give `PreviewDeck.scrollBehavior` to your `MaterialApp` if you want to drag
  lists with the mouse. The wheel works without it.

- `localStorage`, where `shared_preferences` lives, is emptied before every start.
  IndexedDB is not; reset it in `prepare` if your app uses it.
- You have an entry for the web already? Keep it, name it as `entry:`, and start
  with `if (PreviewDeck.on) return deck.run();`.

## Configuration

`preview_deck.yaml`, in the app:

| | default | |
|---|---|---|
| `name` | folder name | title of the page |
| `entry` | `lib/main_preview.dart` | |
| `devices` | `[iphone]` | `iphone`, `iphone-se`, `ipad`, `duo` (a foldable: closed, half, open), or your own: `{id: pixel, name: Pixel, size: 412x915, safe: [24, 0, 24, 0]}` |
| `langs` | `[en]` | |
| `text` | `[1]` | `[1, 1.5]` adds large text |
| `clock` | `2026-01-15T09:41:00` | what time it is in pictures |
| `port` | the first free one | keeps the address the same |
| `flutter_args` | | more arguments for `flutter run`, such as `[--dart-define=ENV=dev]` |

Every device, language and text size listed here gets its own pictures. Devices
that are not listed still work on the command line.

`~/.config/preview_deck.yaml`, optional, for your computer:

| | default | |
|---|---|---|
| `chrome` | found by itself | path to a Chromium |
| `flutter` | `flutter` | `fvm flutter`, for example |
| `nice` | `0` | `19` compiles in the background |
| `min_free_gb` | `0` | refuse to start with less free memory than this (macOS only) |
| `idle_minutes` | `30` | then the compiler stops; the pictures stay |
| `quit_hours` | `24` | then everything stops |
| `port` | `4410` | where to look for a free port |
| `build_gate` | | for computers that queue builds: a shell command that prints a line when it is our turn and ends when its input closes |

## Security

- Everything listens on `127.0.0.1` only. The page refuses requests that come from
  other web sites or use another host name.
- The app itself is served on the next port by Flutter's own development server,
  which has no such checks, as with every `flutter run -d web-server`.
- Commands need a secret that is stored in `~/.cache/preview_deck`, readable by
  your user only. The pictures of your app are there too. Other users of the same
  computer can open the page and the app while they run.
- `chrome`, `flutter` and `build_gate` in `~/.config/preview_deck.yaml` are
  programs that run as you. Copy them from others only if you understand them.
- `pdeck up` compiles and runs the app in the current folder. Treat it like
  `flutter run`: do not use it in a repository you do not trust.
- The Chrome it starts has a profile of its own and is controlled through a pipe,
  not through an open port.
- Nothing is sent anywhere. The tool makes no network requests of its own;
  Flutter and your app may.

## Keep it out of releases

The preview has its own entry, `lib/main_preview.dart`. Nothing that
`lib/main.dart` imports may lead there:

```sh
pdeck check                          # follows the imports, prints the chain if one leads there
pdeck check lib/main_prod.dart       # for other entries
flutter build web && pdeck check build/web     # also searches the finished build
```

It exits with 1 when it finds something, so it can run in CI. Were the preview to
slip into a release all the same, it would only start your app, with the fakes you
gave it. The bridge is off in release builds.

## What it cannot tell you

It is your app in Chrome, not on a phone:

- System fonts, blur, shaders, scrolling and speed differ. Text can be a few
  pixels wider or narrower than on a phone.
- Plugins without a web version do not work. Give the preview fakes for them.
- Every device runs with iOS behaviour and spacing, a custom Android size too.
- The app is not told about the fold. *Half* only draws the crease.
- It finds rows and columns that overflow, Latin and Cyrillic words broken in the
  middle, and lines of text with the edge of a button across them. It does not
  find text that was shortened with `…`.

Tried on macOS 27 (Apple silicon) with Chrome 159, and with Flutter 3.50.4 and
3.38.2. Linux is supported by the code but has never been tried. Windows does not
work.

It takes under 1 GB of memory for the example and about 2 GB for a large app. A
picture takes about a second in a small app and up to 7 in a large one.

## Without the dependency

An app that cannot depend on this package can carry a copy of the one file it
needs: run `pdeck init` before adding the dependency, and `pdeck sync` after
updating the tool.

## Credits

All code here was written for this package. The safe areas of the iPhone and iPad
frames were checked against the presets of
[device_preview](https://pub.dev/packages/device_preview) (MIT, © 2019 Aloïs
Deniel), a good choice when you want to change the device inside your running app.

MIT licensed.
