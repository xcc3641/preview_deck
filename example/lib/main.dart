// The example stays on the library that ships with every supported Flutter.
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

final navigatorKey = GlobalKey<NavigatorState>();
final locale = ValueNotifier('en');
final member = ValueNotifier(false);

void main() => runApp(const TeaApp());

String tr(String en, String de) => locale.value == 'de' ? de : en;

class TeaApp extends StatelessWidget {
  const TeaApp({super.key, this.scrollBehavior});

  final ScrollBehavior? scrollBehavior;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([locale, member]),
    builder: (context, _) => MaterialApp(
      key: ValueKey(locale.value),
      navigatorKey: navigatorKey,
      scrollBehavior: scrollBehavior,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF3F6B4F)),
      home: const TeaList(),
    ),
  );
}

class TeaList extends StatelessWidget {
  const TeaList({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('Teas', 'Tees'))),
    body: ListView(
      children: [
        for (final (name, minutes) in const [
          ('Sencha', 2),
          ('Oolong', 4),
          ('Rooibos', 7),
        ])
          ListTile(
            title: Text(name),
            subtitle: Text('$minutes min'),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => BrewPage(name: name, minutes: minutes),
              ),
            ),
          ),
      ],
    ),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => showShop(context),
      label: Text(
        member.value ? tr('Member', 'Mitglied') : tr('Shop', 'Laden'),
      ),
    ),
  );
}

class BrewPage extends StatefulWidget {
  const BrewPage({super.key, required this.name, required this.minutes});

  final String name;
  final int minutes;

  @override
  State<BrewPage> createState() => _BrewPageState();
}

class _BrewPageState extends State<BrewPage> {
  late double _minutes = widget.minutes.toDouble();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.name)),
    body: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Text(
            '${_minutes.round()} min',
            style: Theme.of(context).textTheme.displayMedium,
          ),
          Slider(
            value: _minutes,
            min: 1,
            max: 10,
            divisions: 9,
            label: tr('Steeping time', 'Ziehzeit'),
            onChanged: (v) => setState(() => _minutes = v),
          ),
          TextField(
            decoration: InputDecoration(labelText: tr('Note', 'Notiz')),
          ),
        ],
      ),
    ),
  );
}

Future<void> showShop(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  builder: (context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.all(24),
      // Too wide in German at large text, on purpose: see what `pdeck sheet` says.
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(tr('Tea box, 12 kinds', 'Teekiste mit 12 verschiedenen Sorten')),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('Order', 'Bestellen')),
          ),
        ],
      ),
    ),
  ),
);
