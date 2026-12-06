import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/editor/repl_ansi_style.dart';
import 'package:pyrite_ide/core/services/editor/repl_transcript_controller.dart';

void main() {
  test('preserves normal CRLF output across chunks', () {
    final transcript = ReplTranscriptController();

    transcript.append('hello\r');
    transcript.append('\nworld');

    expect(transcript.text, 'hello\nworld');
  });

  test('removes ANSI control sequences from display text', () {
    final transcript = ReplTranscriptController();

    transcript.append('\x1b[32mready\x1b[0m');

    expect(transcript.text, 'ready');
  });

  test('handles backspace without affecting previous lines', () {
    final transcript = ReplTranscriptController();

    transcript.append('ab\bc\nnext');

    expect(transcript.text, 'ac\nnext');
  });

  test('renders a standalone carriage return immediately', () {
    final transcript = ReplTranscriptController();

    transcript.append('working\r');

    expect(transcript.text, '');
  });

  test('drops the oldest lines once the buffer exceeds maxLines', () {
    final transcript = ReplTranscriptController(maxLines: 4);

    transcript.append('a\nb\nc\nd\ne\nf\n');

    // The trailing newline leaves the live line empty, so the retained window
    // is the last four entries: d, e, f and the empty line still being typed.
    expect(transcript.lineCount, 4);
    expect(transcript.text, 'd\ne\nf\n');
    expect(transcript.droppedLines, 3);
  });

  test('keeps a single live line when the limit is one', () {
    final transcript = ReplTranscriptController(maxLines: 1);

    transcript.append('first\nsecond');

    expect(transcript.lineCount, 1);
    expect(transcript.text, 'second');
  });

  test('resets the dropped-line count on clear', () {
    final transcript = ReplTranscriptController(maxLines: 2);

    transcript.append('a\nb\nc\n');
    expect(transcript.droppedLines, greaterThan(0));

    transcript.clear();

    expect(transcript.droppedLines, 0);
    expect(transcript.isEmpty, isTrue);
  });

  group('SGR styling', () {
    /// The style covering [offset], or the plain style when none does.
    ReplAnsiStyle styleAt(ReplTranscriptController transcript, int offset) {
      for (final run in transcript.ansiRuns) {
        if (offset >= run.start && offset < run.end) return run.style;
      }
      return ReplAnsiStyle.none;
    }

    test('keeps the escape out of the text and exposes absolute runs', () {
      final transcript = ReplTranscriptController();

      transcript.append('plain \x1b[31mred\x1b[0m tail');

      expect(transcript.text, 'plain red tail');
      expect(transcript.ansiRuns, hasLength(1));
      final run = transcript.ansiRuns.single;
      expect(transcript.text.substring(run.start, run.end), 'red');
      expect(
        styleAt(transcript, run.start).foreground,
        const ReplAnsiColor.palette(1),
      );
      expect(styleAt(transcript, 0).isPlain, isTrue);
    });

    test('merges neighbouring text that shares one style', () {
      final transcript = ReplTranscriptController();

      transcript.append('\x1b[1;34mone ');
      transcript.append('two');

      expect(transcript.ansiRuns, hasLength(1));
      expect(transcript.ansiRuns.single.length, 7);
      expect(transcript.text, 'one two');
    });

    test('a style carries across a newline', () {
      final transcript = ReplTranscriptController();

      transcript.append('\x1b[32mfirst\nsecond');

      expect(transcript.text, 'first\nsecond');
      expect(styleAt(transcript, 0).foreground, const ReplAnsiColor.palette(2));
      expect(styleAt(transcript, 6).foreground, const ReplAnsiColor.palette(2));
      // The joining newline is inside no run, so the two lines stay two runs
      // that a span builder can treat as disjoint.
      expect(transcript.ansiRuns, hasLength(2));
    });

    test('a carriage-return rewrite drops the overwritten styles', () {
      final transcript = ReplTranscriptController();

      transcript.append('\x1b[31mworking\r');
      expect(transcript.text, '');
      expect(transcript.ansiRuns, isEmpty);

      transcript.append('done');
      expect(transcript.text, 'done');
      expect(styleAt(transcript, 0).foreground, const ReplAnsiColor.palette(1));
    });

    test('CRLF keeps the line and its colour', () {
      final transcript = ReplTranscriptController();

      transcript.append('\x1b[35mhello\r\nworld');

      expect(transcript.text, 'hello\nworld');
      expect(styleAt(transcript, 0).foreground, const ReplAnsiColor.palette(5));
      expect(styleAt(transcript, 6).foreground, const ReplAnsiColor.palette(5));
    });

    test('backspace shortens the run that covered the removed character', () {
      final transcript = ReplTranscriptController();

      transcript.append('\x1b[32mab\x08c');

      expect(transcript.text, 'ac');
      expect(transcript.ansiRuns, hasLength(1));
      expect(transcript.ansiRuns.single.end, 2);
    });

    test('runs follow the text after the oldest lines are dropped', () {
      final transcript = ReplTranscriptController(maxLines: 3);

      transcript.append('\x1b[31ma\n\x1b[32mb\n\x1b[33mc\n\x1b[34md\n');

      expect(transcript.text, 'c\nd\n');
      for (final run in transcript.ansiRuns) {
        expect(run.end, lessThanOrEqualTo(transcript.text.length));
      }
      expect(
        transcript.text.substring(
          transcript.ansiRuns.first.start,
          transcript.ansiRuns.first.end,
        ),
        'c',
      );
      expect(styleAt(transcript, 0).foreground, const ReplAnsiColor.palette(3));
      expect(styleAt(transcript, 2).foreground, const ReplAnsiColor.palette(4));
    });

    test('256-colour and truecolor runs keep their numbers', () {
      final transcript = ReplTranscriptController();

      transcript.append('\x1b[38;5;196mred\x1b[0m \x1b[38;2;1;2;3mrgb');

      final first = transcript.ansiRuns.first.style.foreground;
      expect(first, const ReplAnsiColor.palette(196));
      final second = transcript.ansiRuns.last.style.foreground;
      expect(second, const ReplAnsiColor.rgb(1, 2, 3));
    });

    test('cursor-control sequences stay dropped', () {
      final transcript = ReplTranscriptController();

      transcript.append('\x1b[2J\x1b[1Akept\x1b[K');

      expect(transcript.text, 'kept');
      expect(transcript.ansiRuns, isEmpty);
    });
  });
}
