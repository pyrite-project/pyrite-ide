import 'package:pyrite_ide/core/services/device/sync_ignore.dart';

/// Splits the comma-separated glob text a search field shows into patterns.
///
/// Blank entries are dropped so `"*.py, , src/**"` parses to two patterns; a
/// trailing comma while typing must not turn into an empty pattern that
/// matches everything. Comment lines are kept here and discarded by
/// [SearchGlobFilter], which is the layer that knows they are comments.
List<String> parseGlobList(String text) => [
  for (final part in text.split(','))
    if (part.trim().isNotEmpty) part.trim(),
];

/// Joins [globs] back into the text the include/exclude fields show.
///
/// The inverse of [parseGlobList] for the values it produces, so a field can
/// round-trip through the options without reformatting itself on every build.
String formatGlobList(List<String> globs) => globs.join(', ');

/// Include/exclude globs a search applies to each candidate file.
///
/// Matching reuses [SyncIgnorePattern], the `.pyrsyncignore` matcher, so a
/// search filter means the same thing as the ignore list the user already
/// knows: `*` stays inside one path segment, `**` spans segments, `?` is one
/// character, a pattern without `/` matches at any depth, and a pattern that
/// names a directory also covers everything below it. One glob engine rather
/// than two keeps the two features from drifting apart.
///
/// Paths are matched **relative to the scan root**, always `/`-separated, so
/// `src/**` means the same thing whether the project sits at `C:\work\app` or
/// `/home/me/app`, and scanning a subdirectory does not need the patterns
/// rewritten.
class SearchGlobFilter {
  const SearchGlobFilter._(this.includes, this.excludes);

  /// A filter that accepts every path.
  const SearchGlobFilter.none() : includes = const [], excludes = const [];

  /// Compiles the user's include and exclude lists.
  ///
  /// Patterns that are blank or start with `#` are dropped, exactly like the
  /// ignore file; a list of nothing but comments therefore means "not set".
  factory SearchGlobFilter.parse({
    List<String> includeGlobs = const [],
    List<String> excludeGlobs = const [],
  }) => SearchGlobFilter._(_compile(includeGlobs), _compile(excludeGlobs));

  /// Patterns a file must match at least one of; empty means "any file".
  final List<SyncIgnorePattern> includes;

  /// Patterns that rule a file out even when an include matched it.
  final List<SyncIgnorePattern> excludes;

  /// Whether any pattern survived parsing.
  ///
  /// Callers use this to skip per-file matching entirely; an inactive filter
  /// must never be passed down as "nothing is allowed".
  bool get isActive => includes.isNotEmpty || excludes.isNotEmpty;

  /// Whether [relativePath] may be searched.
  ///
  /// Exclude wins over include: a path the user explicitly excluded is gone
  /// even if an include glob also covers it, which is what makes
  /// `*.py` + `build/**` mean "Python files outside build".
  bool allows(String relativePath) {
    final normalized = _normalize(relativePath);
    for (final pattern in excludes) {
      if (pattern.matches(normalized)) return false;
    }
    if (includes.isEmpty) return true;
    for (final pattern in includes) {
      if (pattern.matches(normalized)) return true;
    }
    return false;
  }

  static List<SyncIgnorePattern> _compile(List<String> globs) {
    final patterns = <SyncIgnorePattern>[];
    for (final glob in globs) {
      final pattern = SyncIgnorePattern.tryParse(glob);
      if (pattern != null) patterns.add(pattern);
    }
    return List.unmodifiable(patterns);
  }
}

/// Normalizes a path to the form patterns are written against.
///
/// Windows separators and a leading `./` or `/` are the same path restated,
/// so they are folded away before matching.
String _normalize(String relativePath) {
  var normalized = relativePath.replaceAll('\\', '/');
  while (normalized.startsWith('./')) {
    normalized = normalized.substring(2);
  }
  while (normalized.startsWith('/')) {
    normalized = normalized.substring(1);
  }
  return normalized;
}
