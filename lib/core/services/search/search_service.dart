import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/services/file/local_backend.dart';
import 'package:pyrite_ide/core/services/search/glob_filter.dart';

/// Files larger than this are skipped from content search to avoid reading
/// huge binaries into memory.
const int maxSearchFileSize = 5 * 1024 * 1024;

/// How many leading bytes are sampled to decide whether a file is binary.
const int binaryProbeSize = 8192;

/// Search query plus the toggles that shape how the pattern is compiled.
class SearchOptions {
  const SearchOptions({
    this.pattern = '',
    this.isRegExp = false,
    this.caseSensitive = false,
    this.wholeWord = false,
    this.replaceText = '',
    this.includeGlobs = const [],
    this.excludeGlobs = const [],
    this.scopePath,
  });

  final String pattern;
  final bool isRegExp;
  final bool caseSensitive;
  final bool wholeWord;

  /// Replacement text used by the cross-file replace action.
  final String replaceText;

  /// Globs a file must match at least one of, else an empty list for "any".
  ///
  /// Matched against the path relative to the scan root, `/`-separated — see
  /// [SearchGlobFilter].
  final List<String> includeGlobs;

  /// Globs that rule a file out even when an include matched it.
  final List<String> excludeGlobs;

  /// Directory to scan instead of the workspace root.
  ///
  /// `null` means the whole workspace. [SearchRunner] refuses a path outside
  /// the workspace so a stray absolute path cannot turn a project search into
  /// a disk-wide walk.
  final String? scopePath;

  bool get isEmpty => pattern.isEmpty;

  /// The compiled include/exclude pair, rebuilt on access.
  ///
  /// [SearchOptions] is a const value, so the compiled regexps cannot be
  /// stored on it; both search halves read this once per run instead of
  /// compiling per file.
  SearchGlobFilter get globFilter => SearchGlobFilter.parse(
    includeGlobs: includeGlobs,
    excludeGlobs: excludeGlobs,
  );

  /// Cache key for the set of files [includeGlobs]/[excludeGlobs] select.
  ///
  /// The scan cache in [SearchRunner] stores the files that one glob set
  /// yielded; reusing it under a different set would silently miss files a
  /// widened include should have found, so the cache compares this instead of
  /// the whole query (which only changes the in-memory match).
  String get globSignature =>
      '${includeGlobs.join('|')}::${excludeGlobs.join('|')}';

  SearchOptions copyWith({
    String? pattern,
    bool? isRegExp,
    bool? caseSensitive,
    bool? wholeWord,
    String? replaceText,
    List<String>? includeGlobs,
    List<String>? excludeGlobs,
    String? scopePath,
    bool clearScopePath = false,
  }) => SearchOptions(
    pattern: pattern ?? this.pattern,
    isRegExp: isRegExp ?? this.isRegExp,
    caseSensitive: caseSensitive ?? this.caseSensitive,
    wholeWord: wholeWord ?? this.wholeWord,
    replaceText: replaceText ?? this.replaceText,
    includeGlobs: includeGlobs ?? this.includeGlobs,
    excludeGlobs: excludeGlobs ?? this.excludeGlobs,
    // A nullable field cannot express "unchanged" and "clear" at the same time
    // with a single optional parameter, so clearing gets its own flag.
    scopePath: clearScopePath ? null : (scopePath ?? this.scopePath),
  );

  /// Compiles the pattern into a [RegExp].
  ///
  /// In plain-text mode the user input is escaped first; in regex mode it is
  /// used verbatim. Whole-word wrapping is only applied in plain-text mode,
  /// because adding `\b` around an arbitrary regular expression (alternations,
  /// anchors, groups) would change its meaning.
  ///
  /// [multiLine] makes `^` and `$` anchor at line boundaries. Whole-content
  /// matching uses it so anchored patterns keep the per-line semantics the
  /// result list presents.
  RegExp toRegExp({bool multiLine = false}) {
    var source = isRegExp ? pattern : RegExp.escape(pattern);
    if (wholeWord && !isRegExp) {
      source = r'\b' + source + r'\b';
    }
    return RegExp(source, caseSensitive: caseSensitive, multiLine: multiLine);
  }
}

/// One matched line inside a file.
class SearchMatch {
  const SearchMatch({
    required this.lineIndex,
    required this.lineText,
    required this.ranges,
  });

  /// Zero-based line number.
  final int lineIndex;

  /// The (line-ending normalized) text of the matched line.
  final String lineText;

  /// Inclusive-exclusive match spans within [lineText].
  final List<(int start, int end)> ranges;
}

/// All matches found in a single file.
class FileSearchResult {
  const FileSearchResult({required this.filePath, required this.matches});

  final String filePath;
  final List<SearchMatch> matches;

  int get matchCount => matches.length;
}

/// A file's path plus its line-ending normalized text, produced by
/// [scanProject] and consumed by [matchFiles].
typedef ScannedFile = ({String path, String content});

/// Progress snapshot emitted while a search runs.
class SearchProgress {
  const SearchProgress({
    required this.scanned,
    required this.total,
    required this.matchedFiles,
    required this.matchedLines,
  });

  final int scanned;
  final int total;
  final int matchedFiles;
  final int matchedLines;
}

/// Cooperative cancellation token for a running search/replace.
class SearchCancelToken {
  bool cancelled = false;
}

bool _isInsideGitDir(String normalizedPath) =>
    path.split(normalizedPath).contains('.git');

Future<bool> _isBinary(File file) async {
  List<int> bytes;
  try {
    bytes = await file.openRead(0, binaryProbeSize).first;
  } catch (_) {
    return false;
  }
  if (bytes.isEmpty) return false;
  // NUL byte presence is the standard "this is not text" heuristic.
  for (final byte in bytes) {
    if (byte == 0) return true;
  }
  return false;
}

Future<String?> _safeRead(File file) async {
  try {
    return await file.readAsString();
  } catch (_) {
    return null;
  }
}

String _normalizeContent(String content) =>
    content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

/// [filePath] relative to the scan root, `/`-separated for glob matching.
///
/// Returns `null` when the path does not sit under the root, which can only
/// happen for a file the walk never should have yielded; refusing it is safer
/// than matching a stray absolute path against the user's patterns.
String? _relativeToRoot(String filePath, String rootPath) {
  final relative = path.relative(filePath, from: rootPath);
  // `path.relative` answers an absolute path when the two share no ancestor
  // (different Windows drives, say); that is not a project-relative path.
  if (path.isAbsolute(relative)) return null;
  if (relative == '.') return null;
  return relative.replaceAll('\\', '/');
}

/// Resolves the scan root a glob filter must be applied against.
///
/// [matchFiles] runs on an already-scanned snapshot, so it re-applies the same
/// include/exclude set the walk used; without the root the relative paths the
/// patterns describe cannot be rebuilt. Callers inside the app always have the
/// root; a missing one is a programming error, not a user state.
String _requireScanRoot(String? scanRoot, String? scopePath) {
  final root = scanRoot ?? scopePath;
  if (root == null) {
    throw ArgumentError(
      'matchFiles needs scanRoot (or SearchOptions.scopePath) when include/'
      'exclude globs are set',
    );
  }
  return path.normalize(root);
}

/// Line-ending normalized text plus the normalized positions where a `\r`
/// from a `\r\n` pair was dropped.
typedef _NormalizedForReplace = ({String text, List<int> droppedCrAt});

/// Normalizes [content] exactly like [_normalizeContent] while recording where
/// the dropped `\r` characters were.
///
/// Replacement matches against this normalized text because that is what
/// [matchFiles] searched, so the match set and order are identical to the
/// result rows. [droppedCrAt] translates a normalized offset back to the
/// on-disk content, which keeps untouched line endings intact on write.
_NormalizedForReplace _normalizeForReplace(String content) {
  if (!content.contains('\r')) {
    return (text: content, droppedCrAt: const <int>[]);
  }
  final buffer = StringBuffer();
  final droppedCrAt = <int>[];
  var index = 0;
  while (index < content.length) {
    final code = content.codeUnitAt(index);
    if (code == 0x0D &&
        index + 1 < content.length &&
        content.codeUnitAt(index + 1) == 0x0A) {
      // `\r\n` becomes a single `\n`; the newline takes the `\r`'s place, so
      // the dropped character's normalized position is the buffer's current
      // length.
      droppedCrAt.add(buffer.length);
      index += 2;
      buffer.write('\n');
      continue;
    }
    buffer.write(code == 0x0D ? '\n' : content[index]);
    index++;
  }
  return (text: buffer.toString(), droppedCrAt: droppedCrAt);
}

/// Translates [normalizedOffset] in [_normalizeForReplace]'s text back to
/// [content]'s offsets. [droppedCrAt] is sorted ascending.
int _rawOffset(int normalizedOffset, List<int> droppedCrAt) {
  // Every dropped `\r` before the offset shifts the raw position by one.
  var low = 0;
  var high = droppedCrAt.length;
  while (low < high) {
    final mid = (low + high) >> 1;
    if (droppedCrAt[mid] < normalizedOffset) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return normalizedOffset + low;
}

/// Walks [root] once and reads every searchable file's text content.
///
/// This is the slow, disk-bound half of a search. It skips the `.git`
/// directory, files excluded by `.gitignore` (via [gitIgnoredPaths]),
/// binaries, and files larger than [maxSearchFileSize]. Line endings are
/// normalized to `\n` so CRLF projects behave like LF ones. The result is
/// cached by the caller and re-matched in memory by [matchFiles], so typing or
/// toggling match options never repeats this walk.
///
/// `root` is the scan root, which is the workspace or the user's chosen scope
/// directory, never the workspace alone. [SearchOptions.includeGlobs] and
/// [SearchOptions.excludeGlobs] are applied here, before a file is opened, so
/// a narrow filter also avoids reading the files it leaves out. The progress
/// total is the candidate count after that filter, not the walk's raw count.
Future<List<ScannedFile>> scanProject(
  Directory root, {
  SearchOptions options = const SearchOptions(),
  SearchCancelToken? cancel,
  void Function(int scanned, int total)? onProgress,
}) async {
  // A scope directory can vanish between runs; an empty result reads as
  // "nothing to search" instead of surfacing a FileSystemException as a
  // broken search.
  if (!await root.exists()) return const [];

  final globs = options.globFilter;
  final rootPath = path.normalize(root.path);
  final filePaths = <String>[];

  // `followLinks: false` because a recursive walk does not detect cycles: one
  // symlink pointing back at an ancestor would expand forever and leave the
  // search stuck in `running` with no way out but a restart.
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    if (cancel?.cancelled ?? false) return const [];
    if (entity is! File) continue;
    final normalized = path.normalize(entity.path);
    if (_isInsideGitDir(normalized)) continue;
    if (globs.isActive) {
      final relative = _relativeToRoot(normalized, rootPath);
      if (relative == null || !globs.allows(relative)) continue;
    }
    filePaths.add(normalized);
  }

  final ignored = await gitIgnoredPaths(filePaths);
  final candidates = filePaths.where((p) => !ignored.contains(p)).toList();

  final files = <ScannedFile>[];
  var scanned = 0;

  for (final filePath in candidates) {
    if (cancel?.cancelled ?? false) break;
    scanned++;

    final file = File(filePath);
    try {
      if (await file.length() > maxSearchFileSize) {
        onProgress?.call(scanned, candidates.length);
        continue;
      }
      if (await _isBinary(file)) {
        onProgress?.call(scanned, candidates.length);
        continue;
      }
    } catch (_) {
      continue;
    }

    final content = await _safeRead(file);
    if (content != null) {
      files.add((path: filePath, content: _normalizeContent(content)));
    }
    onProgress?.call(scanned, candidates.length);
  }

  return files;
}

/// Pure in-memory match over scanned files — the fast half of a search.
///
/// Uses [RegExp.allMatches] on the whole content and only builds line offsets
/// for files that actually match, so the vast majority of files in a project
/// cost a single regex sweep and nothing else. Matches are grouped per line
/// into the [SearchMatch] structure the results list renders.
///
/// [scanRoot] is the directory [files] were walked from. It is only needed
/// when [SearchOptions.includeGlobs]/[SearchOptions.excludeGlobs] are set:
/// the globs are re-applied here because the caller may be running against a
/// cached snapshot taken before the user changed them, and because the isolate
/// path receives the options without any of the walk's own filtering.
List<FileSearchResult> matchFiles(
  List<ScannedFile> files,
  SearchOptions options, {
  String? scanRoot,
}) {
  if (options.isEmpty) return const [];
  final globs = options.globFilter;
  final rootPath = globs.isActive
      ? _requireScanRoot(scanRoot, options.scopePath)
      : null;
  final regex = options.toRegExp(multiLine: true);
  final results = <FileSearchResult>[];

  for (final scanned in files) {
    if (rootPath != null) {
      final relative = _relativeToRoot(scanned.path, rootPath);
      if (relative == null || !globs.allows(relative)) continue;
    }
    final content = scanned.content;
    // Fast reject: no match anywhere means no line bookkeeping for this file.
    if (!regex.hasMatch(content)) continue;

    final fileMatches = _collectLineMatches(content, regex);
    if (fileMatches.isNotEmpty) {
      results.add(
        FileSearchResult(filePath: scanned.path, matches: fileMatches),
      );
    }
  }

  return results;
}

/// Index of the line containing [offset], given the file's line-start offsets.
int _lineIndexFor(List<int> lineStarts, int offset) {
  var low = 0;
  var high = lineStarts.length - 1;
  while (low < high) {
    final mid = (low + high + 1) >> 1;
    if (lineStarts[mid] <= offset) {
      low = mid;
    } else {
      high = mid - 1;
    }
  }
  return low;
}

/// Line-start offsets of [content], used to group matches by line.
List<int> _lineStarts(String content) {
  final starts = <int>[0];
  for (var i = 0; i < content.length; i++) {
    if (content.codeUnitAt(i) == 0x0A) starts.add(i + 1);
  }
  return starts;
}

/// Exclusive end of line [line]'s text, i.e. the offset of its newline (or
/// the end of [content] for the last line).
int _lineEndFor(String content, List<int> lineStarts, int line) =>
    line + 1 < lineStarts.length ? lineStarts[line + 1] - 1 : content.length;

/// Whether [match] produces a highlight in the results list.
///
/// Zero-length matches and matches that begin on a line terminator clamp to
/// an empty range in [SearchMatch], so [matchFiles] omits them. Replacement
/// uses the same predicate: an ordinal then names exactly one displayed row,
/// and text nobody saw is never edited.
bool _isDisplayedMatch(
  String content,
  List<int> lineStarts,
  RegExpMatch match,
) {
  if (match.start == match.end) return false;
  final line = _lineIndexFor(lineStarts, match.start);
  return match.start < _lineEndFor(content, lineStarts, line);
}

List<SearchMatch> _collectLineMatches(String content, RegExp regex) {
  // Only paid by files that match, unlike the previous whole-file
  // `split('\n')` which ran for every candidate.
  final lineStarts = _lineStarts(content);

  String lineText(int line) {
    final start = lineStarts[line];
    return content.substring(start, _lineEndFor(content, lineStarts, line));
  }

  final byLine = <int, List<(int start, int end)>>{};
  for (final match in regex.allMatches(content)) {
    if (!_isDisplayedMatch(content, lineStarts, match)) continue;
    final line = _lineIndexFor(lineStarts, match.start);
    final lineStart = lineStarts[line];
    // Measured arithmetically rather than via `lineText(line).length`: the
    // substring would be allocated once per match just to be discarded, and
    // the length is exactly the span between the two offsets.
    final length = _lineEndFor(content, lineStarts, line) - lineStart;
    final start = match.start - lineStart;
    var end = match.end - lineStart;
    // A match may span lines (e.g. [\s\S]); display clamps it to its first
    // line so the highlight stays inside [lineText].
    if (end > length) end = length;
    (byLine[line] ??= []).add((start, end));
  }

  final lines = byLine.keys.toList()..sort();
  final matches = <SearchMatch>[];
  for (final line in lines) {
    final ranges = byLine[line]!..sort((a, b) => a.$1.compareTo(b.$1));
    matches.add(
      SearchMatch(lineIndex: line, lineText: lineText(line), ranges: ranges),
    );
  }
  return matches;
}

/// Recursively searches [root] for [options.pattern].
///
/// Composed of a [scanProject] walk plus an in-memory [matchFiles] pass;
/// kept for callers (and tests) that want the whole pipeline in one call.
Future<List<FileSearchResult>> searchInDirectory(
  Directory root,
  SearchOptions options, {
  SearchCancelToken? cancel,
  void Function(SearchProgress progress)? onProgress,
}) async {
  if (options.isEmpty) return const [];

  final files = await scanProject(
    root,
    options: options,
    cancel: cancel,
    onProgress: (scanned, total) => onProgress?.call(
      SearchProgress(
        scanned: scanned,
        total: total,
        matchedFiles: 0,
        matchedLines: 0,
      ),
    ),
  );
  if (cancel?.cancelled ?? false) return const [];

  final results = matchFiles(files, options, scanRoot: root.path);
  var matchedLines = 0;
  for (final result in results) {
    matchedLines += result.matchCount;
  }
  onProgress?.call(
    SearchProgress(
      scanned: files.length,
      total: files.length,
      matchedFiles: results.length,
      matchedLines: matchedLines,
    ),
  );
  return results;
}

/// A match exactly as the results list displays it, paired with the span it
/// covers in the raw on-disk content.
typedef _DisplayedMatch = ({RegExpMatch match, int start, int end});

/// The displayed matches for one file plus the map needed to translate any
/// offset in their normalized text back to the raw file.
typedef _DisplayedMatches = ({
  List<_DisplayedMatch> matches,
  List<int> droppedCrAt,
});

/// The matches [matchFiles] would list for [content], with each span mapped
/// back to [content]'s offsets.
///
/// Matching runs on the line-ending normalized text so the set and order are
/// identical to the ones that produced the result rows. Matches the result
/// list omits (zero-length and line-terminator matches) are omitted here too,
/// which keeps a result ordinal pointing at the row the user clicked even
/// when CRLF normalization changes the raw text.
_DisplayedMatches _displayedMatches(String content, RegExp regex) {
  final normalized = _normalizeForReplace(content);
  final lineStarts = _lineStarts(normalized.text);
  final matches = <_DisplayedMatch>[];
  for (final match in regex.allMatches(normalized.text)) {
    if (!_isDisplayedMatch(normalized.text, lineStarts, match)) continue;
    matches.add((
      match: match,
      start: _rawOffset(match.start, normalized.droppedCrAt),
      end: _rawOffset(match.end, normalized.droppedCrAt),
    ));
  }
  return (matches: matches, droppedCrAt: normalized.droppedCrAt);
}

/// Replaces every match the results list shows in the files that currently
/// hold matches ([results]), writing each changed file back to disk.
///
/// Returns the total number of replacements made. Matching reuses the same
/// normalized text and displayed-match set as the results list, so empty
/// matches are never inserted and CRLF-only match differences never change
/// what gets replaced. Spans are mapped back to the raw file, so untouched
/// line endings are preserved. In regex mode `$1` style group references are
/// honored. Skips files that cannot be read.
Future<int> replaceAllInResults(
  List<FileSearchResult> results,
  SearchOptions options, {
  SearchCancelToken? cancel,
  void Function(int done, int total)? onProgress,
}) async {
  if (options.isEmpty || results.isEmpty) return 0;

  final regex = options.toRegExp(multiLine: true);
  var totalReplacements = 0;
  var done = 0;

  for (final fileResult in results) {
    if (cancel?.cancelled ?? false) break;
    final file = File(fileResult.filePath);
    final content = await _safeRead(file);
    if (content == null) {
      done++;
      onProgress?.call(done, results.length);
      continue;
    }

    final displayed = _displayedMatches(content, regex);
    final matches = displayed.matches;
    if (matches.isEmpty) {
      done++;
      onProgress?.call(done, results.length);
      continue;
    }

    final newContent = _replaceContent(
      content,
      matches,
      options,
      droppedCrAt: displayed.droppedCrAt,
    );
    if (newContent != content) {
      try {
        await file.writeAsString(newContent);
        totalReplacements += matches.length;
      } catch (_) {
        // Leave the file untouched if writing fails (permissions, etc.).
      }
    }
    done++;
    onProgress?.call(done, results.length);
  }

  return totalReplacements;
}

/// Replaces the [occurrenceIndex]-th (0-based, file-internal) match the
/// results list would show for [filePath], writing the file back to disk.
///
/// Returns `true` when a replacement was written. The ordinal is resolved
/// against the same displayed-match set and normalized text the results list
/// used, so it names the row the user clicked; the chosen span is then mapped
/// back to the raw file, preserving untouched line endings and keeping CRLF
/// `\r` characters from shifting the ordinal.
Future<bool> replaceOneOccurrence(
  String filePath,
  SearchOptions options,
  int occurrenceIndex,
) async {
  if (options.isEmpty) return false;
  final file = File(filePath);
  final content = await _safeRead(file);
  if (content == null) return false;

  final regex = options.toRegExp(multiLine: true);
  final displayed = _displayedMatches(content, regex);
  final matches = displayed.matches;
  if (occurrenceIndex < 0 || occurrenceIndex >= matches.length) return false;
  final target = matches[occurrenceIndex];

  final replacement = _expandReplacement(
    target.match,
    options,
    content: content,
    droppedCrAt: displayed.droppedCrAt,
  );
  final newContent =
      content.substring(0, target.start) +
      replacement +
      content.substring(target.end);
  try {
    await file.writeAsString(newContent);
    return true;
  } catch (_) {
    return false;
  }
}

/// Expands [options.replaceText] for one [match].
///
/// In regex mode, `$1`, `$2`, … references are expanded against the match's
/// capture groups (Dart's [String.replaceAll] does not perform this expansion
/// for a [RegExp]). In plain-text mode the replacement is verbatim, so `$1`
/// is inserted literally.
///
/// A `$` followed by digits that do not name a capture group is kept as
/// written. `int.tryParse` rather than `int.parse` matters here: the digits
/// come straight from the user's replacement text, and `$12345678901234567890`
/// overflows a 64-bit int, so parsing it would throw and abort the whole
/// replace instead of inserting the literal text the user typed.
String _expandReplacement(
  Match match,
  SearchOptions options, {
  required String content,
  required List<int> droppedCrAt,
}) {
  if (!options.isRegExp) return options.replaceText;

  // Group text comes from the normalized match, but the bytes written into a
  // raw span must keep the file's own separators. Locate the group inside the
  // match's normalized text, then map that span back to [content] and copy
  // the raw bytes, so a `\r\n` inside a capture stays intact.
  String rawGroup(int index) {
    final text = match.group(index);
    if (text == null) return '';
    if (index == 0) {
      return content.substring(
        _rawOffset(match.start, droppedCrAt),
        _rawOffset(match.end, droppedCrAt),
      );
    }
    if (text.isEmpty) return '';
    final matchText = match.group(0) ?? '';
    final relativeStart = matchText.indexOf(text);
    if (relativeStart < 0) return text;
    final start = match.start + relativeStart;
    return content.substring(
      _rawOffset(start, droppedCrAt),
      _rawOffset(start + text.length, droppedCrAt),
    );
  }

  return options.replaceText.replaceAllMapped(RegExp(r'\$(\d+)'), (group) {
    final reference = group.group(0)!;
    final index = int.tryParse(group.group(1)!);
    if (index == null) return reference;
    if (index > match.groupCount) return reference;
    return rawGroup(index);
  });
}

/// Applies [options.replaceText] to [matches] in [content], leaving every
/// other character untouched.
///
/// [matches] already carries spans in the raw [content] (see
/// [_displayedMatches]), so the regex is never run over the raw text a second
/// time: doing that would also hit zero-length positions and CRLF `\r`
/// characters the results list never displayed.
String _replaceContent(
  String content,
  List<_DisplayedMatch> matches,
  SearchOptions options, {
  required List<int> droppedCrAt,
}) {
  final buffer = StringBuffer();
  var cursor = 0;
  for (final target in matches) {
    buffer.write(content.substring(cursor, target.start));
    buffer.write(
      _expandReplacement(
        target.match,
        options,
        content: content,
        droppedCrAt: droppedCrAt,
      ),
    );
    cursor = target.end;
  }
  buffer.write(content.substring(cursor));
  return buffer.toString();
}
