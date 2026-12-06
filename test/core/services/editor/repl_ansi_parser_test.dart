import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/editor/repl_ansi_parser.dart';
import 'package:pyrite_ide/core/services/editor/repl_ansi_style.dart';

void main() {
  group('applySgr', () {
    test('treats an empty parameter list as a reset', () {
      final styled = applySgr(ReplAnsiStyle.none, '31');

      expect(applySgr(styled, ''), ReplAnsiStyle.none);
      expect(applySgr(styled, '0'), ReplAnsiStyle.none);
    });

    test('maps the 16 base and bright colours', () {
      final red = applySgr(ReplAnsiStyle.none, '31');
      expect(red.foreground, const ReplAnsiColor.palette(1));

      final brightGreen = applySgr(ReplAnsiStyle.none, '92');
      expect(brightGreen.foreground, const ReplAnsiColor.palette(10));

      final background = applySgr(ReplAnsiStyle.none, '44');
      expect(background.background, const ReplAnsiColor.palette(4));

      final brightBackground = applySgr(ReplAnsiStyle.none, '101');
      expect(brightBackground.background, const ReplAnsiColor.palette(9));
    });

    test('sets text attributes independently', () {
      final style = applySgr(ReplAnsiStyle.none, '1;2;3;4;7;8');

      expect(style.bold, isTrue);
      expect(style.dim, isTrue);
      expect(style.italic, isTrue);
      expect(style.underline, isTrue);
      expect(style.reverse, isTrue);
      expect(style.conceal, isTrue);
      expect(style.isPlain, isFalse);
    });

    test('clears attributes without touching the colour', () {
      final styled = applySgr(ReplAnsiStyle.none, '1;4;31');

      final normal = applySgr(styled, '22;24');

      expect(normal.bold, isFalse);
      expect(normal.underline, isFalse);
      expect(normal.foreground, const ReplAnsiColor.palette(1));
    });

    test('39 and 49 return to the default colours', () {
      final styled = applySgr(ReplAnsiStyle.none, '31;42');

      expect(applySgr(styled, '39').foreground, isNull);
      expect(applySgr(styled, '49').background, isNull);
      expect(applySgr(styled, '39').background, isNotNull);
    });

    test('parses 256-colour foreground and background', () {
      final style = applySgr(ReplAnsiStyle.none, '38;5;196;48;5;21');

      expect(style.foreground, const ReplAnsiColor.palette(196));
      expect(style.background, const ReplAnsiColor.palette(21));
    });

    test('parses truecolor foreground and background', () {
      final style = applySgr(ReplAnsiStyle.none, '38;2;10;20;30;48;2;40;50;60');

      expect(style.foreground, const ReplAnsiColor.rgb(10, 20, 30));
      expect(style.background, const ReplAnsiColor.rgb(40, 50, 60));
      expect(style.foreground!.isRgb, isTrue);
    });

    test('keeps the colour when a known code precedes an extended one', () {
      final style = applySgr(ReplAnsiStyle.none, '1;38;5;82');

      expect(style.bold, isTrue);
      expect(style.foreground, const ReplAnsiColor.palette(82));
    });

    test('ignores codes it does not model', () {
      final styled = applySgr(ReplAnsiStyle.none, '31');

      final afterUnknown = applySgr(styled, '5;25');

      expect(afterUnknown.foreground, const ReplAnsiColor.palette(1));
    });

    test('leaves the style alone for a truncated extended colour', () {
      final styled = applySgr(ReplAnsiStyle.none, '32');

      expect(applySgr(styled, '38;5'), styled);
      expect(applySgr(styled, '38;2;1;2'), styled);
    });
  });

  group('ReplAnsiStyle', () {
    test('merges equal styles and distinguishes colour kinds', () {
      final first = applySgr(ReplAnsiStyle.none, '1;31');
      final second = applySgr(ReplAnsiStyle.none, '31;1');

      expect(first, second);
      expect(first.hashCode, second.hashCode);
      expect(
        const ReplAnsiColor.palette(1) == const ReplAnsiColor.rgb(1, 0, 0),
        isFalse,
      );
    });

    test('copyWith can clear a colour explicitly', () {
      final styled = applySgr(ReplAnsiStyle.none, '31;42');

      expect(styled.copyWith(foreground: null).foreground, isNull);
      expect(styled.copyWith(background: null).background, isNull);
      expect(styled.copyWith(bold: true).foreground, styled.foreground);
    });
  });
}
