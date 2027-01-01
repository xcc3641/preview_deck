# Example

A tea timer with six pages in four languages. `lib/main.dart` and `lib/words.dart` are the app;
`lib/main_preview.dart` and `preview_deck.yaml` are all that was added to preview it.

```sh
pdeck up
pdeck open brew --lang de
pdeck tap "Timer starten"
pdeck sheet --lang all
```

The shop is too wide in German, on purpose. `pdeck sheet --lang de` finds it.
