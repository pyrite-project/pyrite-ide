import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/features/command_palette/command_palette.dart';
import 'package:pyrite_ide/features/command_palette/palette_entry.dart';

Future<void> _openPalette(
  WidgetTester tester,
  List<PaletteEntry> entries,
) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showCommandPalette(context, entries: entries),
                child: const Text('open palette'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open palette'));
  await tester.pumpAndSettle();
}

PaletteEntry _entry(String id, String title, {String? shortcut}) =>
    PaletteEntry(
      id: id,
      title: title,
      category: PaletteCategory.command,
      shortcut: shortcut,
      onSelect: (context, ref) async {},
    );

void main() {
  testWidgets('renders the combination on rows that have one', (tester) async {
    await _openPalette(tester, [
      _entry('save', 'Save File', shortcut: 'Ctrl+S'),
      _entry('open', 'Open File'),
    ]);

    expect(find.text('Save File'), findsOneWidget);
    expect(find.text('Ctrl+S'), findsOneWidget);
  });

  testWidgets('leaves rows without a binding bare', (tester) async {
    await _openPalette(tester, [_entry('open', 'Open File')]);

    expect(find.text('Open File'), findsOneWidget);
    expect(find.text('Ctrl+S'), findsNothing);
  });
}
