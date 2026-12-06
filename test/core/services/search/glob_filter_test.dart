import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/search/glob_filter.dart';

void main() {
  group('parseGlobList', () {
    test('splits on commas, trims, and drops blanks', () {
      expect(parseGlobList(' *.py , ,src/**  '), ['*.py', 'src/**']);
    });

    test('an empty field yields no patterns', () {
      expect(parseGlobList('   '), isEmpty);
      expect(parseGlobList(',,,'), isEmpty);
    });

    test('formatGlobList round-trips what parseGlobList produced', () {
      final globs = parseGlobList('*.py, src/**, # comment');

      expect(parseGlobList(formatGlobList(globs)), globs);
      expect(formatGlobList(globs), '*.py, src/**, # comment');
    });
  });

  group('SearchGlobFilter', () {
    test('an empty filter allows every path', () {
      const filter = SearchGlobFilter.none();

      expect(filter.isActive, isFalse);
      expect(filter.allows('src/main.py'), isTrue);
    });

    test('include matches at any depth when the pattern has no slash', () {
      final filter = SearchGlobFilter.parse(includeGlobs: ['*.py']);

      expect(filter.allows('main.py'), isTrue);
      expect(filter.allows('src/deep/module.py'), isTrue);
      expect(filter.allows('src/README.md'), isFalse);
    });

    test('a slash anchors the pattern to the scan root', () {
      final filter = SearchGlobFilter.parse(includeGlobs: ['src/*.py']);

      expect(filter.allows('src/main.py'), isTrue);
      expect(filter.allows('nested/src/main.py'), isFalse);
      expect(filter.allows('src/deep/main.py'), isFalse);
    });

    test('** spans directories, including none at all', () {
      final filter = SearchGlobFilter.parse(includeGlobs: ['src/**/*.py']);

      expect(filter.allows('src/main.py'), isTrue);
      expect(filter.allows('src/deep/module.py'), isTrue);
      expect(filter.allows('other/src/main.py'), isFalse);
    });

    test('? matches exactly one character inside a segment', () {
      final filter = SearchGlobFilter.parse(includeGlobs: ['a?.txt']);

      expect(filter.allows('a1.txt'), isTrue);
      expect(filter.allows('ab.txt'), isTrue);
      expect(filter.allows('abc.txt'), isFalse);
      expect(filter.allows('dir/a1.txt'), isTrue);
    });

    test('exclude wins over include', () {
      final filter = SearchGlobFilter.parse(
        includeGlobs: ['*.py'],
        excludeGlobs: ['build/**'],
      );

      expect(filter.allows('src/main.py'), isTrue);
      expect(filter.allows('build/generated.py'), isFalse);
    });

    test('a directory pattern also excludes everything below it', () {
      final filter = SearchGlobFilter.parse(excludeGlobs: ['node_modules']);

      expect(filter.allows('node_modules/pkg/index.js'), isFalse);
      expect(filter.allows('src/node_modules/index.js'), isFalse);
      expect(filter.allows('src/index.js'), isTrue);
    });

    test('blank and comment entries are ignored', () {
      final filter = SearchGlobFilter.parse(
        includeGlobs: ['', '   ', '# just a note'],
      );

      expect(filter.isActive, isFalse);
      expect(filter.allows('src/main.py'), isTrue);
    });

    test('a leading ./ or / on a path does not change the answer', () {
      final filter = SearchGlobFilter.parse(includeGlobs: ['src/*.py']);

      expect(filter.allows('./src/main.py'), isTrue);
      expect(filter.allows('/src/main.py'), isTrue);
      expect(filter.allows(r'src\main.py'), isTrue);
    });
  });
}
