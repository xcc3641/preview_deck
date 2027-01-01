// The example stays on the library that ships with every supported Flutter.
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import 'words.dart';

final member = ValueNotifier(false);

void main() => runApp(const TeaApp());

class TeaApp extends StatelessWidget {
  const TeaApp({super.key, this.scrollBehavior});

  final ScrollBehavior? scrollBehavior;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([locale, member]),
    builder: (context, _) => MaterialApp(
      scrollBehavior: scrollBehavior,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF3F6B4F),
        scaffoldBackgroundColor: const Color(0xFFF7F5EE),
        appBarTheme: const AppBarTheme(backgroundColor: Color(0xFFF7F5EE)),
      ),
      home: const TeaList(),
    ),
  );
}

class Tea {
  const Tea(this.name, this.about, this.minutes, this.color);

  final String name, about;
  final int minutes;
  final Color color;
}

const teas = [
  Tea('Sencha', 'green', 2, Color(0xFF8DAA5B)),
  Tea('Oolong', 'oolong', 4, Color(0xFFC79A4B)),
  Tea('Rooibos', 'rooibos', 7, Color(0xFFB2573A)),
  Tea('Mint', 'mint', 6, Color(0xFF5E9C86)),
];

void go(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

class TeaList extends StatelessWidget {
  const TeaList({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr('teas')),
      actions: [
        IconButton(
          tooltip: tr('notes'),
          onPressed: () => go(context, const NotesPage()),
          icon: const Icon(Icons.edit_note),
        ),
        IconButton(
          tooltip: tr('settings'),
          onPressed: () => go(context, const SettingsPage()),
          icon: const Icon(Icons.tune),
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final tea in teas)
          Card.filled(
            color: Colors.white,
            margin: const EdgeInsets.only(bottom: 12),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              contentPadding: const EdgeInsets.all(16),
              leading: Cup(tea.color, size: 52),
              title: Text(tea.name),
              subtitle: Text(tr(tea.about)),
              trailing: Text('${tea.minutes} ${tr('min')}'),
              onTap: () => go(context, BrewPage(tea)),
            ),
          ),
      ],
    ),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => showShop(context),
      icon: const Icon(Icons.shopping_bag_outlined),
      label: Text(tr(member.value ? 'member' : 'shop')),
    ),
  );
}

/// A cup of tea, seen from above.
class Cup extends StatelessWidget {
  const Cup(this.color, {super.key, required this.size});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: const Color(0xFFE9E4D4), width: size / 9),
    ),
  );
}

class BrewPage extends StatefulWidget {
  const BrewPage(this.tea, {super.key});

  final Tea tea;

  @override
  State<BrewPage> createState() => _BrewPageState();
}

class _BrewPageState extends State<BrewPage> {
  late double _minutes = widget.tea.minutes.toDouble();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.tea.name)),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Center(child: Cup(widget.tea.color, size: 220)),
        const SizedBox(height: 32),
        Text(
          '${_minutes.round()} ${tr('min')}',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.displayMedium,
        ),
        Slider(
          value: _minutes,
          min: 1,
          max: 10,
          divisions: 9,
          label: tr('steep'),
          onChanged: (v) => setState(() => _minutes = v),
        ),
        const SizedBox(height: 16),
        TextField(
          decoration: InputDecoration(
            labelText: tr('note'),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: () => showReady(context),
          child: Text(tr('start')),
        ),
      ],
    ),
  );
}

Future<void> showReady(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    icon: const Icon(Icons.emoji_food_beverage_outlined, size: 40),
    title: Text(tr('ready')),
    content: Text(tr('enjoy')),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('again')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('done')),
      ),
    ],
  ),
);

Future<void> showShop(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  builder: (context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.all(24),
      // Too wide in German, on purpose: see what `pdeck sheet --lang de` says.
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(tr('box')),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('order')),
          ),
        ],
      ),
    ),
  ),
);

class NotesPage extends StatelessWidget {
  const NotesPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('notes'))),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final (tea, note) in [(teas[0], 'note1'), (teas[1], 'note2')])
          Card.filled(
            color: Colors.white,
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  Text(
                    tea.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(tr(note)),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  var _sound = true, _strong = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('settings'))),
    body: ListView(
      children: [
        SwitchListTile(
          title: Text(tr('sound')),
          value: _sound,
          onChanged: (v) => setState(() => _sound = v),
        ),
        SwitchListTile(
          title: Text(tr('strong')),
          value: _strong,
          onChanged: (v) => setState(() => _strong = v),
        ),
      ],
    ),
  );
}
