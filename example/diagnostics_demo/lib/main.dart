import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

void main() => runApp(const DemoApp());

/// Breaks on purpose, so hub's diagnostics have something to find.
class DemoApp extends StatelessWidget {
  const DemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Hub diagnostics demo',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2142E8)),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _native = MethodChannel('hub_diagnostics_demo');

  var _count = 0;

  void _open(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Diagnostics demo')),
      body: ListView(
        children: [
          ListTile(
            title: const Text('Count'),
            trailing: Text('$_count'),
            onTap: () => setState(() => _count++),
          ),
          ListTile(
            title: const Text('Overflow'),
            onTap: () => _open(const OverflowPage()),
          ),
          ListTile(
            title: const Text('Text field'),
            onTap: () => _open(const TextPage()),
          ),
          ListTile(
            title: const Text('Dart exception'),
            onTap: () => throw StateError('Thrown on purpose'),
          ),
          ListTile(
            title: const Text('Kotlin crash'),
            onTap: () => _native.invokeMethod<void>('crash'),
          ),
          ListTile(
            title: const Text('Native crash'),
            onTap: () => Process.killPid(pid, ProcessSignal.sigabrt),
          ),
          ListTile(
            title: const Text('Freeze'),
            onTap: () => _native.invokeMethod<void>('freeze'),
          ),
        ],
      ),
    );
  }
}

class OverflowPage extends StatelessWidget {
  const OverflowPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Overflow')),
      body: const Row(
        children: [
          SizedBox(width: 300, child: Text('Left')),
          SizedBox(width: 300, child: Text('Right')),
        ],
      ),
    );
  }
}

class TextPage extends StatelessWidget {
  const TextPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Text field')),
      body: const Padding(
        padding: EdgeInsets.all(16),
        child: TextField(decoration: InputDecoration(labelText: 'Name')),
      ),
    );
  }
}
