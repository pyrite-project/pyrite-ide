import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/pages/settings/editor.dart';

/// Pumps one recorder row.
Future<List<String>> _pumpTile(
  WidgetTester tester, {
  String value = 'Ctrl+S',
  List<String> conflicts = const [],
}) async {
  final recorded = <String>[];
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: ShortcutRecorderTile(
            title: I18nKey.keybindingsActionSave,
            value: value,
            conflictLabels: conflicts,
            onChanged: recorded.add,
          ),
        ),
      ),
    ),
  );
  return recorded;
}

/// Pumps one recorder row and taps it into recording mode.
Future<List<String>> _startRecording(
  WidgetTester tester, {
  String value = 'Ctrl+S',
  List<String> conflicts = const [],
}) async {
  final recorded = await _pumpTile(tester, value: value, conflicts: conflicts);
  await tester.tap(find.byType(ListTile));
  await tester.pump();
  return recorded;
}

void main() {
  testWidgets('records a standalone key without a modifier', (tester) async {
    final recorded = await _startRecording(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await tester.pump();

    expect(recorded, ['F5']);
  });

  testWidgets('records Escape, which used to cancel the recording', (
    tester,
  ) async {
    final recorded = await _startRecording(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(recorded, ['Esc']);
  });

  testWidgets('still needs a modifier for a printable key', (tester) async {
    final recorded = await _startRecording(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.pump();

    expect(recorded, isEmpty);
    // Still recording: the row keeps showing the hint instead of a value.
    expect(find.text('Ctrl+S'), findsNothing);
  });

  testWidgets('records a modified key', (tester) async {
    final recorded = await _startRecording(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(recorded, ['Ctrl+K']);
  });

  testWidgets('shows the actions a recording collides with', (tester) async {
    await _pumpTile(tester, conflicts: ['查找']);

    expect(find.textContaining('查找'), findsOneWidget);
  });

  testWidgets('shows no conflict row when the combination is free', (
    tester,
  ) async {
    await _pumpTile(tester);

    expect(find.text('Ctrl+S'), findsOneWidget);
    expect(find.textContaining('冲突'), findsNothing);
  });
}
