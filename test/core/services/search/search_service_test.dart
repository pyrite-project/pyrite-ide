import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/search/search_service.dart';

void main() {
  group('SearchOptions.toRegExp', () {
    test('plain text is escaped and case-insensitive by default', () {
      final regex = const SearchOptions(pattern: 'foo.bar').toRegExp();
      expect(regex.isCaseSensitive, isFalse);
      // The dot is literal, so it matches the literal "foo.bar".
      expect(regex.hasMatch('FOO.BAR'), isTrue);
      // But not a differing character in the dot position.
      expect(regex.hasMatch('fooxbar'), isFalse);
    });

    test('case sensitive respects the flag', () {
      final regex = const SearchOptions(
        pattern: 'Foo',
        caseSensitive: true,
      ).toRegExp();
      expect(regex.hasMatch('foo'), isFalse);
      expect(regex.hasMatch('Foo'), isTrue);
    });

    test('regex mode treats the pattern as a regular expression', () {
      final regex = const SearchOptions(
        pattern: r'f.o',
        isRegExp: true,
      ).toRegExp();
      expect(regex.hasMatch('fXo'), isTrue);
    });

    test('whole word only applies in plain-text mode', () {
      final regex = const SearchOptions(
        pattern: 'bar',
        wholeWord: true,
      ).toRegExp();
      expect(regex.hasMatch('foobar'), isFalse);
      expect(regex.hasMatch('bar'), isTrue);
      // With regex mode, whole-word wrapping is skipped.
      final regexRe = const SearchOptions(
        pattern: 'bar',
        isRegExp: true,
        wholeWord: true,
      ).toRegExp();
      expect(regexRe.hasMatch('foobar'), isTrue);
    });

    test('multiLine anchors at line boundaries', () {
      // Anchors are regex syntax, so they only carry meaning in regex mode —
      // plain-text mode escapes the caret.
      final regex = const SearchOptions(
        pattern: '^bar',
        isRegExp: true,
      ).toRegExp(multiLine: true);
      expect(regex.hasMatch('foo\nbar'), isTrue);
      expect(
        const SearchOptions(
          pattern: '^bar',
          isRegExp: true,
        ).toRegExp().hasMatch('foo\nbar'),
        isFalse,
      );
    });
  });

  group('SearchOptions globs', () {
    test('copyWith carries include/exclude globs and the scope', () {
      const initial = SearchOptions(pattern: 'foo');
      final options = initial.copyWith(
        includeGlobs: const ['*.py'],
        excludeGlobs: const ['build/**'],
        scopePath: '/work/src',
      );

      expect(options.pattern, 'foo');
      expect(options.includeGlobs, ['*.py']);
      expect(options.excludeGlobs, ['build/**']);
      expect(options.scopePath, '/work/src');
    });

    test('clearScopePath clears without losing the other fields', () {
      const initial = SearchOptions(
        pattern: 'foo',
        scopePath: '/work/src',
        includeGlobs: ['*.py'],
      );

      final cleared = initial.copyWith(clearScopePath: true);

      expect(cleared.scopePath, isNull);
      expect(cleared.includeGlobs, ['*.py']);
      expect(cleared.copyWith(scopePath: '/work/lib').scopePath, '/work/lib');
    });

    test('globSignature tracks exactly the include/exclude set', () {
      const initial = SearchOptions(pattern: 'foo');

      expect(
        initial.globSignature,
        initial.copyWith(pattern: 'bar').globSignature,
      );
      expect(
        initial.copyWith(includeGlobs: ['*.py']).globSignature,
        isNot(initial.globSignature),
      );
      expect(
        initial.copyWith(includeGlobs: ['*.py']).globSignature,
        initial.copyWith(includeGlobs: ['*.py'], pattern: 'x').globSignature,
      );
      expect(
        initial.copyWith(excludeGlobs: ['build/**']).globSignature,
        isNot(initial.globSignature),
      );
    });

    test('globFilter reports only real patterns as active', () {
      expect(const SearchOptions().globFilter.isActive, isFalse);
      expect(
        const SearchOptions(includeGlobs: ['', '# note']).globFilter.isActive,
        isFalse,
      );
      expect(
        const SearchOptions(excludeGlobs: ['build/**']).globFilter.isActive,
        isTrue,
      );
    });
  });

  group('matchFiles', () {
    test('groups several hits on one line into ordered ranges', () {
      final files = [
        (path: '/p/a.txt', content: 'foo bar foo baz\nnothing\nfoo!'),
      ];

      final results = matchFiles(files, const SearchOptions(pattern: 'foo'));

      expect(results, hasLength(1));
      final matches = results.first.matches;
      expect(matches, hasLength(2));
      expect(matches[0].lineIndex, 0);
      expect(matches[0].lineText, 'foo bar foo baz');
      expect(matches[0].ranges, [(0, 3), (8, 11)]);
      expect(matches[1].lineIndex, 2);
      expect(matches[1].lineText, 'foo!');
      expect(matches[1].ranges, [(0, 3)]);
    });

    test('anchors keep per-line semantics over whole content', () {
      final files = [(path: '/p/a.txt', content: 'alpha\nbeta alpha\n')];

      final results = matchFiles(
        files,
        const SearchOptions(pattern: '^alpha', isRegExp: true),
      );

      expect(results, hasLength(1));
      expect(results.first.matches, hasLength(1));
      expect(results.first.matches.first.lineIndex, 0);
    });

    test('files without matches are omitted', () {
      final files = [
        (path: '/p/a.txt', content: 'nothing here'),
        (path: '/p/b.txt', content: 'a needle'),
      ];

      final results = matchFiles(files, const SearchOptions(pattern: 'needle'));

      expect(results.map((r) => r.filePath), ['/p/b.txt']);
      expect(results.first.matches.first.ranges, [(2, 8)]);
    });

    test('include/exclude globs re-apply to already scanned files', () {
      final root = Directory.systemTemp.path;
      final pyPath = path.join(root, 'main.py');
      final txtPath = path.join(root, 'notes.txt');
      final buildPath = path.join(root, 'build', 'generated.py');
      final files = [
        (path: pyPath, content: 'needle'),
        (path: txtPath, content: 'needle'),
        (path: buildPath, content: 'needle'),
      ];

      final results = matchFiles(
        files,
        const SearchOptions(
          pattern: 'needle',
          includeGlobs: ['*.py'],
          excludeGlobs: ['build/**'],
        ),
        scanRoot: root,
      );

      expect(results.map((r) => r.filePath), [pyPath]);
    });

    test('scopePath supplies the relative base when scanRoot is absent', () {
      final root = Directory.systemTemp.path;
      final pyPath = path.join(root, 'main.py');
      final files = [
        (path: pyPath, content: 'needle'),
        (path: path.join(root, 'readme.md'), content: 'needle'),
      ];

      final results = matchFiles(
        files,
        SearchOptions(
          pattern: 'needle',
          includeGlobs: const ['*.py'],
          scopePath: root,
        ),
      );

      expect(results.map((r) => r.filePath), [pyPath]);
    });

    test('globs without any root are a programming error', () {
      expect(
        () => matchFiles([
          (path: '/p/a.py', content: 'needle'),
        ], const SearchOptions(pattern: 'needle', includeGlobs: ['*.py'])),
        throwsArgumentError,
      );
    });
  });

  group('scanProject', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('pyrite_scan_');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('normalizes CRLF line endings into the cache', () async {
      await File(path.join(temp.path, 'a.txt')).writeAsString('a\r\nb\r\nc');

      final files = await scanProject(temp);

      expect(files, hasLength(1));
      expect(files.single.content, 'a\nb\nc');
    });

    test(
      'include/exclude globs drop candidates before they are read',
      () async {
        await File(path.join(temp.path, 'main.py')).writeAsString('needle');
        await File(path.join(temp.path, 'notes.txt')).writeAsString('needle');
        final src = Directory(path.join(temp.path, 'src', 'deep'))
          ..createSync(recursive: true);
        await File(path.join(src.path, 'module.py')).writeAsString('needle');
        final build = Directory(path.join(temp.path, 'build'))..createSync();
        await File(
          path.join(build.path, 'generated.py'),
        ).writeAsString('needle');

        final totals = <int>[];
        final files = await scanProject(
          temp,
          options: const SearchOptions(
            includeGlobs: ['*.py'],
            excludeGlobs: ['build/**'],
          ),
          onProgress: (scanned, total) => totals.add(total),
        );

        String relative(String filePath) =>
            path.relative(filePath, from: temp.path).replaceAll('\\', '/');
        expect(files.map((f) => relative(f.path)).toSet(), {
          'main.py',
          'src/deep/module.py',
        });
        // The progress total counts the filtered candidates, not every file the
        // walk happened to pass.
        expect(totals, isNotEmpty);
        expect(totals.last, 2);
      },
    );

    test('globs match relative to the directory actually scanned', () async {
      final pkg = Directory(path.join(temp.path, 'pkg'))
        ..createSync(recursive: true);
      await File(path.join(pkg.path, 'a.py')).writeAsString('needle');
      final deep = Directory(path.join(pkg.path, 'deep'))..createSync();
      await File(path.join(deep.path, 'b.py')).writeAsString('needle');

      final nested = await scanProject(
        pkg,
        options: const SearchOptions(includeGlobs: ['*.py']),
      );
      expect(nested, hasLength(2));

      // `pkg/*.py` is anchored at the scan root, which is already `pkg` here,
      // so it names `pkg/pkg/...` and matches nothing.
      final anchored = await scanProject(
        pkg,
        options: const SearchOptions(includeGlobs: ['pkg/*.py']),
      );
      expect(anchored, isEmpty);

      final excluding = await scanProject(
        pkg,
        options: const SearchOptions(excludeGlobs: ['deep/**']),
      );
      expect(
        excluding.map(
          (f) => path.relative(f.path, from: pkg.path).replaceAll('\\', '/'),
        ),
        ['a.py'],
      );
    });

    test('a missing scan root yields no files instead of throwing', () async {
      final gone = Directory(path.join(temp.path, 'gone'));

      final files = await scanProject(
        gone,
        options: const SearchOptions(includeGlobs: ['*.py']),
      );

      expect(files, isEmpty);
    });
  });

  group('searchInDirectory', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('pyrite_search_');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('finds matches across nested files', () async {
      await File(
        path.join(temp.path, 'a.txt'),
      ).writeAsString('hello world\nfoo bar baz\n');
      await File(
        path.join(temp.path, 'b.dart'),
      ).writeAsString('class Foo {}\n  world;\n');
      final sub = Directory(path.join(temp.path, 'sub'))..createSync();
      await File(path.join(sub.path, 'c.txt')).writeAsString('world again');

      final results = await searchInDirectory(
        temp,
        const SearchOptions(pattern: 'world'),
      );

      expect(results.length, 3);
      var total = 0;
      for (final file in results) {
        total += file.matchCount;
      }
      expect(total, 3);
    });

    test('include/exclude globs shape which files are searched', () async {
      await File(path.join(temp.path, 'a.py')).writeAsString('world');
      await File(path.join(temp.path, 'b.txt')).writeAsString('world');
      final build = Directory(path.join(temp.path, 'build'))..createSync();
      await File(path.join(build.path, 'c.py')).writeAsString('world');

      final results = await searchInDirectory(
        temp,
        const SearchOptions(
          pattern: 'world',
          includeGlobs: ['*.py'],
          excludeGlobs: ['build/**'],
        ),
      );

      expect(results.map((r) => path.basename(r.filePath)), ['a.py']);
    });

    test('skips files inside a .git directory', () async {
      final gitDir = Directory(path.join(temp.path, '.git'))..createSync();
      await File(path.join(gitDir.path, 'config')).writeAsString('world');

      final results = await searchInDirectory(
        temp,
        const SearchOptions(pattern: 'world'),
      );

      expect(results.any((r) => r.filePath.contains('.git')), isFalse);
    });

    test('skips binary files', () async {
      final binary = File(path.join(temp.path, 'img.bin'));
      await binary.writeAsBytes([0, 1, 2, 0, 3, 4]);

      final results = await searchInDirectory(
        temp,
        const SearchOptions(pattern: 'anything'),
      );

      expect(results, isEmpty);
    });

    test('empty pattern yields no results', () async {
      final results = await searchInDirectory(temp, const SearchOptions());
      expect(results, isEmpty);
    });

    test('returns nothing when cancelled early', () async {
      await File(path.join(temp.path, 'a.txt')).writeAsString('needle here');
      final token = SearchCancelToken()..cancelled = true;

      final results = await searchInDirectory(
        temp,
        const SearchOptions(pattern: 'needle'),
        cancel: token,
      );

      expect(results, isEmpty);
    });
  });

  group('replaceAllInResults', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('pyrite_replace_');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('replaces every occurrence and writes back to disk', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('foo bar foo\n');

      final results = await searchInDirectory(
        temp,
        const SearchOptions(pattern: 'foo', replaceText: 'baz'),
      );
      final replaced = await replaceAllInResults(
        results,
        const SearchOptions(pattern: 'foo', replaceText: 'baz'),
      );

      expect(replaced, 2);
      expect(await file.readAsString(), 'baz bar baz\n');
    });

    test('honors regex group references', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('color: red');

      final results = await searchInDirectory(
        temp,
        const SearchOptions(pattern: r'color: (\w+)', isRegExp: true),
      );
      final replaced = await replaceAllInResults(
        results,
        const SearchOptions(
          pattern: r'color: (\w+)',
          isRegExp: true,
          replaceText: r'tint: $1',
        ),
      );

      expect(replaced, 1);
      expect(await file.readAsString(), 'tint: red');
    });

    test('replaces only whole words when wholeWord is set', () async {
      // The preview only lists `cat` as a whole word, so `concat` must survive
      // the replace — otherwise the edit rewrites text nobody approved.
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('cat concat cat\n');

      final options = const SearchOptions(
        pattern: 'cat',
        wholeWord: true,
        replaceText: 'dog',
      );
      final results = await searchInDirectory(temp, options);
      final replaced = await replaceAllInResults(results, options);

      expect(replaced, 2);
      expect(await file.readAsString(), 'dog concat dog\n');
    });

    test('replaces case-insensitively when caseSensitive is false', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('Foo foo FOO\n');

      final options = const SearchOptions(pattern: 'foo', replaceText: 'bar');
      final results = await searchInDirectory(temp, options);
      final replaced = await replaceAllInResults(results, options);

      expect(replaced, 3);
      expect(await file.readAsString(), 'bar bar bar\n');
    });

    test('replaces only the matches the results list shows', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('a b');

      // `\s*` also matches the empty string at every position, but the
      // results list only renders the non-empty space between the two
      // letters. Replacing the empty matches would insert text at positions
      // nobody saw.
      const options = SearchOptions(
        pattern: r'\s*',
        isRegExp: true,
        replaceText: '_',
      );
      final results = await searchInDirectory(temp, options);
      expect(results.single.matches.single.ranges, [(1, 2)]);

      final replaced = await replaceAllInResults(results, options);

      expect(replaced, 1);
      expect(await file.readAsString(), 'a_b');
    });

    test(
      'line-start whitespace regex does not rewrite empty matches',
      () async {
        final file = File(path.join(temp.path, 'a.txt'));
        await file.writeAsString('  foo\nbar\n');

        const options = SearchOptions(
          pattern: r'^\s*',
          isRegExp: true,
          replaceText: '>',
        );
        final results = await searchInDirectory(temp, options);
        // Only the leading run of spaces is non-empty; the empty matches at the
        // later line starts are not listed.
        expect(results.single.matchCount, 1);
        expect(results.single.matches.single.ranges, [(0, 2)]);

        final replaced = await replaceAllInResults(results, options);

        expect(replaced, 1);
        expect(await file.readAsString(), '>foo\nbar\n');
      },
    );

    test('replaces displayed matches on CRLF files without line-ending '
        'matches', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('foo\r\nbar\r\n');

      // On the normalized text the result list has two matches, "foo" and
      // "bar". The raw file also exposes each `\r` to this pattern, and those
      // matches are not rows in the list, so they must not be replaced.
      const options = SearchOptions(
        pattern: r'\r|\S+',
        isRegExp: true,
        replaceText: 'X',
      );
      final results = await searchInDirectory(temp, options);
      expect(results.single.matchCount, 2);

      final replaced = await replaceAllInResults(results, options);

      expect(replaced, 2);
      expect(await file.readAsString(), 'X\r\nX\r\n');
    });

    test('keeps a CRLF separator inside an expanded group reference', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('a\r\nb');

      const options = SearchOptions(
        pattern: r'a(\s*)b',
        isRegExp: true,
        replaceText: r'a<$1>b',
      );
      final replaced = await replaceAllInResults([
        FileSearchResult(filePath: file.path, matches: const []),
      ], options);

      expect(replaced, 1);
      expect(await file.readAsString(), 'a<\r\n>b');
    });

    test('keeps a CRLF separator inside the whole-match reference', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('a\r\nb');

      const options = SearchOptions(
        pattern: r'a\s*b',
        isRegExp: true,
        replaceText: r'<$0>',
      );
      final replaced = await replaceAllInResults([
        FileSearchResult(filePath: file.path, matches: const []),
      ], options);

      expect(replaced, 1);
      expect(await file.readAsString(), '<a\r\nb>');
    });

    test(
      'keeps an unusable group reference literal instead of failing',
      () async {
        final file = File(path.join(temp.path, 'a.txt'));
        await file.writeAsString('color: red\n');

        // The digit run overflows a 64-bit int, so parsing it must not throw;
        // the reference does not name a group, so it stays as typed. The same
        // rule covers an in-range-looking index past the match's group count.
        const options = SearchOptions(
          pattern: r'color: (\w+)',
          isRegExp: true,
          replaceText: r'$1 $99 $123456789012345678901234567890',
        );
        final results = await searchInDirectory(temp, options);
        final replaced = await replaceAllInResults(results, options);

        expect(replaced, 1);
        expect(
          await file.readAsString(),
          'red \$99 \$123456789012345678901234567890\n',
        );
      },
    );
  });

  group('replaceOneOccurrence', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('pyrite_replace_one_');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('replaces only the nth occurrence', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('one two one two');

      final ok = await replaceOneOccurrence(
        file.path,
        const SearchOptions(pattern: 'two', replaceText: 'X'),
        1,
      );

      expect(ok, isTrue);
      expect(await file.readAsString(), 'one two one X');
    });

    test('keeps CRLF endings of untouched lines', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('foo\r\nfoo\r\n');

      final ok = await replaceOneOccurrence(
        file.path,
        const SearchOptions(pattern: 'foo', replaceText: 'bar'),
        1,
      );

      expect(ok, isTrue);
      expect(await file.readAsString(), 'foo\r\nbar\r\n');
    });

    test(
      'targets the occurrence the results list shows on CRLF files',
      () async {
        final file = File(path.join(temp.path, 'a.txt'));
        await file.writeAsString('foo\r\nbar\r\n');

        // The result list is built from normalized text, where this pattern has
        // exactly two matches: "foo" and "bar". On the raw file each `\r` is an
        // extra match, so a raw ordinal would place ordinal 1 on the end of the
        // previous line instead of on the "bar" row the user clicked.
        const options = SearchOptions(
          pattern: r'\r|\S+',
          isRegExp: true,
          replaceText: 'X',
        );
        final results = await searchInDirectory(temp, options);
        expect(results.single.matches.map((m) => m.lineText), ['foo', 'bar']);

        final ok = await replaceOneOccurrence(file.path, options, 1);

        expect(ok, isTrue);
        expect(await file.readAsString(), 'foo\r\nX\r\n');
      },
    );

    test('keeps a CRLF separator inside a group reference', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('a\r\nb');

      final ok = await replaceOneOccurrence(
        file.path,
        const SearchOptions(
          pattern: r'a(\s*)b',
          isRegExp: true,
          replaceText: r'a<$1>b',
        ),
        0,
      );

      expect(ok, isTrue);
      expect(await file.readAsString(), 'a<\r\n>b');
    });

    test('returns false when the occurrence does not exist', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('one two');

      final ok = await replaceOneOccurrence(
        file.path,
        const SearchOptions(pattern: 'two', replaceText: 'X'),
        5,
      );

      expect(ok, isFalse);
      expect(await file.readAsString(), 'one two');
    });

    test('expands regex group references in regex mode', () async {
      final file = File(path.join(temp.path, 'a.txt'));
      await file.writeAsString('color: red\ncolor: blue');

      final ok = await replaceOneOccurrence(
        file.path,
        const SearchOptions(
          pattern: r'color: (\w+)',
          isRegExp: true,
          replaceText: r'tint: $1',
        ),
        1,
      );

      expect(ok, isTrue);
      expect(await file.readAsString(), 'color: red\ntint: blue');
    });
  });
}
