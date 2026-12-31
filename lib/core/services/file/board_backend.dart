import 'dart:convert';
import 'dart:io' as io;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/models/settings.dart';
import 'package:pyrite_ide/core/services/device/file_hash.dart';
import 'package:pyrite_ide/core/services/device/sync_ignore.dart';
import 'package:pyrite_ide/core/services/device/transfer_control.dart';
import 'package:pyrite_ide/core/services/file/file_ops.dart';
import 'package:pyrite_ide/core/services/file/file_rename.dart';
import 'package:pyrite_ide/core/services/file/file_sort.dart';
import 'package:pyrite_ide/core/services/file/file_transfer_mode_provider.dart';
import 'package:pyrite_ide/core/services/logging/app_log.dart';
import 'package:pyrite_ide/core/services/project/private_path.dart';
import 'package:pyrite_ide/core/services/serial/active_device_provider.dart';
import 'package:pyrite_ide/core/services/serial/device_executor.dart';
import 'package:pyrite_ide/core/services/serial/repl_mode_provider.dart';
import 'package:pyrite_ide/core/services/serial/serial_byte_queue.dart';
import 'package:pyrite_ide/core/services/serial/serial_provider.dart';
import 'package:pyrite_ide/core/services/serial/web_repl_provider.dart';
import 'package:super_tree/super_tree.dart';

// ---------------------------------------------------------------------------
// Wire codec
// ---------------------------------------------------------------------------

String encodeBoardFileText(String value) => base64.encode(utf8.encode(value));

String decodeBoardFileText(String value) {
  return utf8.decode(base64.decode(value));
}

String encodeBoardFileBytes(List<int> value) => base64.encode(value);

Uint8List decodeBoardFileBytes(String value) => base64.decode(value);

String boardFileTextExpression(String value) {
  return '_decode_text(${jsonEncode(encodeBoardFileText(value))})';
}

// ---------------------------------------------------------------------------
// Models
// ---------------------------------------------------------------------------

enum BoardFileEntryType { file, folder }

class BoardFileEntry {
  final String path;
  final String name;
  final BoardFileEntryType type;

  /// File size in bytes when the listing reported it. `null` for folders and
  /// for backends/listings that do not carry metadata.
  final int? size;

  /// Raw `st_mtime` (seconds since the epoch) when reported.
  ///
  /// Many MicroPython ports return 0 or an RTC-relative value, so callers must
  /// treat a non-positive value as "no timestamp" instead of 1970.
  final int? modifiedSeconds;

  const BoardFileEntry({
    required this.path,
    required this.name,
    required this.type,
    this.size,
    this.modifiedSeconds,
  });

  bool get isFolder => type == BoardFileEntryType.folder;

  /// Modification time, or `null` when the board did not report a usable one.
  DateTime? get modified {
    final seconds = modifiedSeconds;
    if (seconds == null || seconds <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  }
}

// ---------------------------------------------------------------------------
// Abstract interface
// ---------------------------------------------------------------------------

abstract class BoardFileBackend {
  Future<List<BoardFileEntry>> listDirectory({String path = '/'});
  Future<List<BoardFileEntry>> listTree({
    String path = '/',
    bool includeMetadata = false,
  });
  Future<String> readTextFile(String path);
  Future<Uint8List> readFileBytes(
    String path, {
    void Function(int received, int total)? onProgress,
  });
  Future<void> writeTextFile(String path, String content);
  Future<void> writeFileBytes(
    String path,
    List<int> bytes, {
    void Function(int sent, int total)? onProgress,
  });
  Future<void> deleteFile(String path);
  Future<void> deleteFolder(String path);
  Future<void> rename(String path, String newName);
  Future<void> move(String oldPath, String newPath);
  Future<void> createFolder(String path);
  Future<void> pathExists(String path);

  /// Free bytes available on the filesystem holding [path], or `null` when the
  /// device cannot report it (no `os.statvfs`, zeroed tuple, ...).
  ///
  /// Returning `null` is a normal outcome, not an error: callers degrade to
  /// skipping the space pre-flight instead of blocking the transfer.
  Future<int?> freeSpaceBytes({String path = '/'});

  /// CRC-32 checksums of the given board files, keyed by path as given.
  ///
  /// Files that are missing or unreadable are omitted. Throws when the device
  /// cannot compute checksums at all; callers treat that as "cannot compare"
  /// and transfer normally.
  Future<Map<String, int>> hashFiles(Iterable<String> paths);
}

class BoardFileBackendException implements Exception {
  final String message;
  const BoardFileBackendException(this.message);
  @override
  String toString() => 'BoardFileBackendException: $message';
}

class BoardFileProtocolException extends BoardFileBackendException {
  const BoardFileProtocolException(super.message);
  @override
  String toString() => 'BoardFileProtocolException: $message';
}

// ---------------------------------------------------------------------------
// Serial implementation
// ---------------------------------------------------------------------------

class SerialBoardFileBackend implements BoardFileBackend {
  static const _resultMarker = '__PYRITE_BOARD_FILE_RESULT__';
  static const _renameTargetExistsMarker = '__PYRITE_RENAME_TARGET_EXISTS__';

  /// Device signals readiness for data transfer (matches CLI's 'READY').
  static const _writeReadyMarker = 'PYRITE_WRITE_READY';

  /// Host/device end-of-transfer handshake byte (matches CLI's 'ok').
  static const _writeDoneMarker = 'PYRITE_WRITE_DONE';
  static const _longTimeout = Duration(seconds: 60);
  static const _defaultChunkSize = 2048;
  static const _defaultWriteChunkSize = 2048;
  static const _rawWriteAckEvery = 1;

  static final _boardPath = path.Context(style: path.Style.posix);

  final Ref ref;

  /// Cached free heap from the last successful probe. `null` = not probed yet.
  int? _cachedFreeHeap;

  SerialBoardFileBackend(this.ref);

  bool get _usesWebRepl =>
      ref.read(activeDeviceTransportProvider) == ActiveDeviceTransport.webRepl;

  /// Returns a safe chunk size for file I/O based on cached device memory.
  ///
  /// Probes `gc.mem_free()` on the device once, then caches the result.
  /// Returns [_defaultChunkSize] when probing fails or has not run yet.
  int get _safeChunkSize {
    final free = _cachedFreeHeap;
    if (free == null) return _defaultChunkSize;
    if (free < 4 * 1024) return 256;
    if (free < 8 * 1024) return 512;
    if (free < 16 * 1024) return 1024;
    if (free < 32 * 1024) return 2048;
    if (free < 64 * 1024) return 4096;
    return 8192;
  }

  /// Returns a safe write chunk size.  Write operations need extra headroom
  /// for the base64 decode buffer and file write buffer on the device, so
  /// this is more conservative than [_safeChunkSize] (roughly half).
  int get _safeWriteChunkSize {
    final free = _cachedFreeHeap;
    if (free == null) return _defaultWriteChunkSize;
    if (free < 4 * 1024) return 64;
    if (free < 8 * 1024) return 128;
    if (free < 16 * 1024) return 256;
    if (free < 32 * 1024) return 512;
    if (free < 64 * 1024) return 1024;
    return 2048;
  }

  /// Probe the device for free heap memory.  Caches the result so
  /// subsequent calls are free.  Silently returns on failure.
  Future<void> _probeFreeHeap() async {
    if (_cachedFreeHeap != null) return;
    try {
      final raw = await runPythonOnActiveDevice(
        ref,
        _wrapSimplePython('''
import gc
_emit_ok(gc.mem_free())
'''),
        timeout: const Duration(seconds: 5),
      );
      final value = _extractValue(raw);
      if (value is int) {
        _cachedFreeHeap = value;
        AppLog.d('transfer', 'device free heap: ${value}B');
      } else if (value is num) {
        _cachedFreeHeap = value.toInt();
        AppLog.d('transfer', 'device free heap: ${value.toInt()}B');
      }
    } catch (e) {
      AppLog.d('transfer', 'heap probe failed: $e');
    }
  }

  static const _maxRetries = 2;

  /// Retry [action] up to [_maxRetries] times on transient errors.
  ///
  /// Protocol errors ([BoardFileProtocolException]) are never retried
  /// because they indicate deterministic failures (missing marker, bad
  /// JSON, etc.). User-initiated cancellation is never retried.
  /// Only runtime errors (timeout, connection drop, etc.) are retried
  /// with exponential backoff.
  Future<T> _withRetry<T>(
    Future<T> Function() action, {
    int maxRetries = _maxRetries,
  }) async {
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        return await action();
      } catch (e) {
        if (e is SerialCancelledException) {
          AppLog.w('transfer', 'user cancelled, not retrying');
          rethrow;
        }
        if (attempt == maxRetries || e is BoardFileProtocolException) rethrow;
        AppLog.w('transfer', 'attempt ${attempt + 1} failed: $e');
        _cachedFreeHeap = null;
        await Future<void>.delayed(Duration(milliseconds: 500 * (attempt + 1)));
      }
    }
    throw StateError('unreachable');
  }

  @override
  Future<List<BoardFileEntry>> listDirectory({String path = '/'}) async {
    final value = await _runJsonValue(
      _wrapSimplePython('''
base = ${boardFileTextExpression(path)}
if base != '/' and base.endswith('/'):
  base = base[:-1]
items = []
for entry in os.ilistdir(base):
  name = entry[0]
  mode = entry[1] if len(entry) > 1 else 0
  item_path = '/' + name if base == '/' else base + '/' + name
  is_dir = bool(mode & 0x4000) if mode else False
  items.append({
    'path_b64': _encode_text(item_path),
    'name_b64': _encode_text(name),
    'type': 'folder' if is_dir else 'file',
  })
_emit_ok(items)
'''),
    );
    return _parseEntries(value);
  }

  @override
  Future<List<BoardFileEntry>> listTree({
    String path = '/',
    bool includeMetadata = false,
  }) async {
    final metadataStatements = includeMetadata
        ? '''
    try:
      _st = os.stat(item_path)
      _size = _st[6]
      _mtime = _st[8] if len(_st) > 8 else 0
    except Exception:
      _size = -1
      _mtime = 0
'''
        : '''
    _size = -1
    _mtime = 0
''';
    final value = await _runJsonValue(
      _wrapSimplePython('''
base = ${boardFileTextExpression(path)}
if base != '/' and base.endswith('/'):
  base = base[:-1]

def walk(base_path):
  result = []
  for entry in os.ilistdir(base_path):
    name = entry[0]
    mode = entry[1] if len(entry) > 1 else 0
    item_path = '/' + name if base_path == '/' else base_path + '/' + name
    is_dir = bool(mode & 0x4000) if mode else False
$metadataStatements    result.append({
      'path_b64': _encode_text(item_path),
      'name_b64': _encode_text(name),
      'type': 'folder' if is_dir else 'file',
      'size': _size,
      'mtime': _mtime,
    })
    if is_dir:
      result.extend(walk(item_path))
  return result

_emit_ok(walk(base))
'''),
      timeout: _longTimeout,
    );
    return _parseEntries(value);
  }

  @override
  Future<String> readTextFile(String path) async {
    return utf8.decode(await readFileBytes(path));
  }

  @override
  Future<Uint8List> readFileBytes(
    String path, {
    void Function(int received, int total)? onProgress,
  }) async {
    return _withRetry(() async {
      if (_usesWebRepl) {
        await _probeFreeHeap();
        return _readFileBytesWebRepl(path, onProgress: onProgress);
      }
      final effectiveMode = resolveFileTransferMode(
        ref.read(replModeProvider),
        ref.read(fileTransferModeProvider),
      );
      if (effectiveMode == FileTransferMode.chunked) {
        await _probeFreeHeap();
        return _readFileBytesChunked(path, onProgress: onProgress);
      }
      return runPythonReadDeviceFile(ref, path, onProgress: onProgress);
    });
  }

  Future<Uint8List> _readFileBytesWebRepl(
    String path, {
    void Function(int received, int total)? onProgress,
  }) async {
    final sizeValue = await _runJsonValue(
      _wrapSimplePython('''
_emit_ok(os.stat(${boardFileTextExpression(path)})[6])
'''),
    );
    if (sizeValue is! num || sizeValue < 0) {
      throw BoardFileProtocolException(
        'File size response is not a number: $sizeValue',
      );
    }

    final fileSize = sizeValue.toInt();
    return ref
        .read(webReplProvider.notifier)
        .getFile(path, expectedSize: fileSize, onProgress: onProgress);
  }

  /// Thonny-style chunked download. Size lookup, open, reads, and close all
  /// happen inside one REPL transaction.
  Future<Uint8List> _readFileBytesChunked(
    String path, {
    void Function(int received, int total)? onProgress,
  }) async {
    final chunkSize = _safeChunkSize;
    final encodedPath = jsonEncode(encodeBoardFileText(path));
    late Uint8List result;
    await runPythonInReplSession(ref, (session, replMode) async {
      Future<String> execute(String code) =>
          session.executeCommand(code, mode: replMode, timeout: _longTimeout);

      final sizeOutput = await execute('''
import ubinascii
try:
  import uos as os
except ImportError:
  import os
__pyrite_read_path = ubinascii.a2b_base64($encodedPath).decode()
print(os.stat(__pyrite_read_path)[6])
__pyrite_read_fp = open(__pyrite_read_path, 'rb')
''');
      final fileSize = int.tryParse(sizeOutput.trim());
      if (fileSize == null || fileSize < 0) {
        throw BoardFileProtocolException(
          'File size response is not a number: ${sizeOutput.trim()}',
        );
      }
      result = Uint8List(fileSize);
      onProgress?.call(0, fileSize);
      var offset = 0;
      try {
        while (offset < fileSize) {
          final length = math.min(chunkSize, fileSize - offset);
          final output = await execute('''
print(ubinascii.b2a_base64(__pyrite_read_fp.read($length)).decode().strip())
''');
          final chunk = decodeBoardFileBytes(output.trim());
          if (chunk.length != length) {
            throw BoardFileProtocolException(
              'Read chunk size mismatch: expected $length, got ${chunk.length}',
            );
          }
          result.setRange(offset, offset + length, chunk);
          offset += length;
          onProgress?.call(offset, fileSize);
        }
      } finally {
        try {
          await execute('''
__pyrite_read_fp.close()
del __pyrite_read_fp
del __pyrite_read_path
''');
        } catch (error) {
          // The read already has its bytes; a failed handle cleanup only
          // matters when the board starts refusing the next open.
          AppLog.d('board', 'closing board file handle failed', error: error);
        }
      }
    });
    return result;
  }

  @override
  Future<void> writeTextFile(String path, String content) async {
    await writeFileBytes(path, utf8.encode(content));
  }

  @override
  Future<void> writeFileBytes(
    String path,
    List<int> bytes, {
    void Function(int sent, int total)? onProgress,
  }) async {
    if (_usesWebRepl) {
      await _probeFreeHeap();
      await _withRetry(
        () => _writeFileBytesWebRepl(path, bytes, onProgress: onProgress),
      );
      return;
    }

    final mode = ref.read(replModeProvider);
    final preferredMode = ref.read(fileTransferModeProvider);
    final transferMode = resolveFileTransferMode(mode, preferredMode);
    await _probeFreeHeap();
    // Per-file detail: one INFO line per completed write (below, in the
    // executor) is the record a reader wants; this is the context that only
    // matters while debugging a slow or retried write.
    AppLog.d(
      'transfer',
      'write $path ${AppLog.humanBytes(bytes.length)} mode=$mode '
          'transferMode=$transferMode chunk=$_safeWriteChunkSize '
          'freeHeap=$_cachedFreeHeap',
    );

    if (transferMode == FileTransferMode.chunked) {
      await _writeFileBytesChunked(path, bytes, onProgress: onProgress);
      return;
    }

    // The resolver only returns streaming while using raw REPL.
    final target = boardFileTextExpression(path);
    final tempPath = _temporaryPathFor(path);
    final temp = boardFileTextExpression(tempPath);
    final payload = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final timeoutSeconds = 60 + (payload.length / 20000).ceil();
    final baudRate = ref.read(serialProvider).baudRate;
    final ackEvery = baudRate <= 57600 ? 1 : _rawWriteAckEvery;
    AppLog.d(
      'transfer',
      'rawUpload ackEvery=$ackEvery baud=$baudRate '
          'timeout=${timeoutSeconds}s temp=$tempPath',
    );

    await _withRetry(
      () => runPythonOnDeviceWithRawInput(
        ref,
        _buildWriteFileScript(
          target: target,
          temp: temp,
          remaining: payload.length,
          chunkSize: _safeWriteChunkSize,
          ackEvery: ackEvery,
        ),
        payload,
        startupTimeout: const Duration(seconds: 10),
        completionTimeout: Duration(seconds: timeoutSeconds),
        readyMarker: utf8.encode(_writeReadyMarker),
        doneMarker: utf8.encode(_writeDoneMarker),
        chunkSize: _safeWriteChunkSize,
        ackEvery: ackEvery,
        onProgress: onProgress,
      ),
    );
  }

  Future<void> _writeFileBytesWebRepl(
    String targetPath,
    List<int> bytes, {
    void Function(int sent, int total)? onProgress,
  }) async {
    final payload = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final totalSize = payload.length;
    final tempPath = _temporaryPathFor(targetPath);
    final transferPath = utf8.encode(tempPath).length <= 64
        ? tempPath
        : targetPath;
    var committed = false;
    try {
      await ref
          .read(webReplProvider.notifier)
          .putFile(transferPath, payload, onProgress: onProgress);
      if (transferPath != targetPath) {
        await _runJsonValue(
          _wrapSimplePython('''
actual = os.stat(${boardFileTextExpression(tempPath)})[6]
if actual != $totalSize:
  raise Exception('file size mismatch: expected $totalSize, got ' + str(actual))
try:
  os.remove(${boardFileTextExpression(targetPath)})
except OSError:
  pass
os.rename(${boardFileTextExpression(tempPath)}, ${boardFileTextExpression(targetPath)})
_emit_ok(True)
'''),
          timeout: _longTimeout,
        );
      }
      committed = true;
    } finally {
      if (!committed && transferPath != targetPath) {
        try {
          await _runJsonValue(
            _wrapSimplePython('''
try:
  os.remove(${boardFileTextExpression(tempPath)})
except OSError:
  pass
_emit_ok(True)
'''),
          );
        } catch (error) {
          // A temp file left behind shows up later as "flash is full".
          AppLog.w(
            'board',
            'removing the partial upload failed path=$tempPath',
            error: error,
          );
        }
      }
    }
  }

  Future<void> _writeFileBytesChunked(
    String targetPath,
    List<int> bytes, {
    void Function(int sent, int total)? onProgress,
  }) async {
    final payload = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final totalSize = payload.length;
    onProgress?.call(0, totalSize);

    final tempPath = _temporaryPathFor(targetPath);
    final tempExpr = boardFileTextExpression(tempPath);
    final targetExpr = boardFileTextExpression(targetPath);
    final timeoutSeconds = 60 + (payload.length / 20000).ceil();
    final commandTimeout = Duration(seconds: timeoutSeconds);
    final chunkSize = ref.read(replModeProvider) == ReplMode.paste
        ? math.min(_safeWriteChunkSize, 128)
        : _safeWriteChunkSize;

    await _withRetry(
      () => runPythonInReplSession(ref, (session, replMode) async {
        Future<void> expectQuiet(String script) async {
          final output = await session.executeCommand(
            script,
            mode: replMode,
            timeout: commandTimeout,
          );
          if (output.trim().isNotEmpty) {
            throw BoardFileProtocolException(
              'Unexpected board output during file write: '
              '${output.length <= 240 ? output : '${output.substring(0, 240)}...'}',
            );
          }
        }

        var committed = false;
        try {
          await expectQuiet('''
import ubinascii
try:
  import uos as os
except ImportError:
  import os
def _decode_text(value):
  return ubinascii.a2b_base64(value).decode()

__pyrite_target = $targetExpr
__pyrite_tmp = $tempExpr
__pyrite_written = 0
try:
  os.remove(__pyrite_tmp)
except OSError:
  pass
__pyrite_fp = open(__pyrite_tmp, 'wb')

def __pyrite_W(value):
  global __pyrite_written
  data = ubinascii.a2b_base64(value)
  __pyrite_written += __pyrite_fp.write(data)
  __pyrite_fp.flush()
''');

          var offset = 0;
          while (offset < totalSize) {
            final end = (offset + chunkSize < totalSize)
                ? offset + chunkSize
                : totalSize;
            await expectQuiet(
              "__pyrite_W('${base64Encode(payload.sublist(offset, end))}')",
            );
            offset = end;
            onProgress?.call(offset, totalSize);
          }

          await expectQuiet('''
__pyrite_fp.close()
try:
  os.remove(__pyrite_target)
except OSError:
  pass
os.rename(__pyrite_tmp, __pyrite_target)
__pyrite_actual = os.stat(__pyrite_target)[6]
if __pyrite_actual != $totalSize:
  raise Exception('file size mismatch: expected $totalSize, got ' + str(__pyrite_actual))
del __pyrite_W
del __pyrite_written
del __pyrite_target
del __pyrite_tmp
del __pyrite_fp
del __pyrite_actual
''');
          committed = true;
        } finally {
          if (!committed) {
            try {
              await expectQuiet('''
try:
  __pyrite_fp.close()
except Exception:
  pass
try:
  os.remove(__pyrite_tmp)
except Exception:
  pass
''');
            } catch (error) {
              AppLog.w(
                'board',
                'cleanup after a failed chunked write failed path=$targetPath',
                error: error,
              );
            }
          }
        }
      }),
    );

    onProgress?.call(totalSize, totalSize);
  }

  static String _buildWriteFileScript({
    required String target,
    required String temp,
    required int remaining,
    required int chunkSize,
    required int ackEvery,
  }) {
    return '''
import sys
try:
  import uos as os
except ImportError:
  import os
import ubinascii
def _log(msg):
  try:
    sys.stderr.write('[DEV-LOG] ' + msg + '\\n')
    sys.stderr.flush()
  except Exception:
    pass

def _decode_text(value):
  return ubinascii.a2b_base64(value).decode()

target = $target
tmp = $temp
original_size = $remaining
remaining = original_size
ack_every = $ackEvery
chunks_since_ack = 0
chunk_size = $chunkSize

_log('start size=' + str(original_size) + ' chunk=' + str(chunk_size) + ' ack=' + str(ack_every))

try:
  usb = sys.stdin
  try:
    try:
      os.remove(tmp)
    except OSError:
      pass
    f = open(tmp, 'wb')
  except Exception as exc:
    _log('ERROR open: ' + str(exc))
    sys.stdout.write('$_writeDoneMarker')
    try:
      sys.stdout.flush()
    except Exception:
      pass
    raise
  _log('sending READY')
  sys.stdout.write('$_writeReadyMarker')
  try:
    sys.stdout.flush()
  except Exception:
    pass
  try:
    buf = bytearray(chunk_size)
    buf_len = 0
    while remaining:
      line = usb.readline()
      if not line:
        raise Exception('unexpected end of transfer')
      try:
        d = ubinascii.a2b_base64(line)
      except Exception as exc:
        raise Exception('invalid transfer line: len=' + str(len(line)) + ' ' + str(exc))
      if not d or buf_len + len(d) > chunk_size or len(d) > remaining:
        raise Exception('invalid transfer chunk')
      buf[buf_len:buf_len + len(d)] = d
      buf_len += len(d)
      remaining -= len(d)
      if buf_len >= chunk_size or not remaining:
        f.write(buf[:buf_len])
        f.flush()
        buf_len = 0
        chunks_since_ack += 1
        if ack_every and chunks_since_ack % ack_every == 0:
          sys.stdout.write('+')
          try:
            sys.stdout.flush()
          except Exception:
            pass
    f.flush()
  finally:
    f.close()
  try:
    os.remove(target)
  except OSError:
    pass
  try:
    os.rename(tmp, target)
  except Exception:
    try:
      os.remove(tmp)
    except OSError:
      pass
    raise
  actual_size = os.stat(target)[6]
  if actual_size != original_size:
    sys.stdout.write(
      'PYRITE_WRITE_ERR:size mismatch: expected '
      + str(original_size) + ', got ' + str(actual_size) + '\\n')
    sys.stdout.write('$_writeDoneMarker')
    sys.stdout.flush()
    raise Exception('file size mismatch')
  _log('done size=' + str(actual_size))
  sys.stdout.write('$_writeDoneMarker')
  try:
    sys.stdout.flush()
  except Exception:
    pass
except Exception as exc:
  _log('ERROR: ' + str(exc))
  try:
    sys.stdout.write('PYRITE_WRITE_ERR:' + str(exc) + '\\n')
    sys.stdout.write('$_writeDoneMarker')
    sys.stdout.flush()
  except Exception:
    pass
  raise
''';
  }

  @override
  Future<void> deleteFile(String path) async {
    await _runJsonValue(
      _wrapSimplePython('''
os.remove(${boardFileTextExpression(path)})
_emit_ok('DeleteFileSuccessfully')
'''),
    );
  }

  @override
  Future<void> deleteFolder(String path) async {
    await _runJsonValue(
      _wrapSimplePython('''
target = ${boardFileTextExpression(path)}

def delete_recursive(folder):
  for entry in os.ilistdir(folder):
    name = entry[0]
    mode = entry[1] if len(entry) > 1 else 0
    entry_path = folder.rstrip('/') + '/' + name
    is_dir = bool(mode & 0x4000) if mode else False
    if is_dir:
      delete_recursive(entry_path)
    else:
      os.remove(entry_path)
  os.rmdir(folder)

delete_recursive(target)
_emit_ok('DeleteDirSuccessfully')
'''),
      timeout: _longTimeout,
    );
  }

  @override
  Future<void> rename(String sourcePath, String newName) async {
    final targetPath = renamedBoardSiblingPath(sourcePath, newName);
    if (_boardPath.equals(sourcePath, targetPath)) return;

    try {
      await _runJsonValue(
        _wrapSimplePython('''
target = ${boardFileTextExpression(targetPath)}
target_exists = True
try:
  os.stat(target)
except OSError:
  target_exists = False
if target_exists:
  raise Exception('$_renameTargetExistsMarker')
os.rename(${boardFileTextExpression(sourcePath)}, target)
_emit_ok('RenameSuccessfully')
'''),
      );
    } on BoardFileBackendException catch (error) {
      if (error.message.contains(_renameTargetExistsMarker)) {
        throw FileRenameTargetExistsException(targetPath);
      }
      rethrow;
    }
  }

  @override
  Future<void> move(String oldPath, String newPath) async {
    await _runJsonValue(
      _wrapSimplePython('''
os.rename(${boardFileTextExpression(oldPath)}, ${boardFileTextExpression(newPath)})
_emit_ok('MoveSuccessfully')
'''),
    );
  }

  @override
  Future<void> createFolder(String path) async {
    await _runJsonValue(
      _wrapSimplePython('''
try:
  os.mkdir(${boardFileTextExpression(path)})
  _emit_ok('MkdirSuccessfully')
except OSError as exc:
  if len(exc.args) > 0 and exc.args[0] == 17:
    _emit_ok('DirExists')
  else:
    raise
'''),
    );
  }

  @override
  Future<void> pathExists(String path) async {
    await _runJsonValue(
      _wrapSimplePython('''
os.stat(${boardFileTextExpression(path)})
_emit_ok(True)
'''),
    );
  }

  /// Reads `os.statvfs` with the same field interpretation as
  /// `DeviceStatusNotifier` (`f_bsize` = block size, `f_bavail` = free blocks).
  ///
  /// Several MicroPython ports either lack `statvfs` or report a zeroed tuple
  /// on an unmounted filesystem, so every failure path returns `null` and the
  /// caller skips the pre-flight check rather than refusing to upload.
  @override
  Future<int?> freeSpaceBytes({String path = '/'}) async {
    final result = await queryFreeSpaceBytes(ref, path: path);
    return result.freeBytes;
  }

  @override
  Future<Map<String, int>> hashFiles(Iterable<String> paths) async {
    final all = paths.toSet().toList();
    final result = <String, int>{};
    // One REPL transaction per batch keeps the device-side checksum dict
    // small; embedded heaps cannot always hold a whole workspace at once.
    const batchSize = 50;
    for (var start = 0; start < all.length; start += batchSize) {
      final batch = all.sublist(start, math.min(start + batchSize, all.length));
      final value = await _runJsonValue(
        _wrapSimplePython('''
paths = [${batch.map(boardFileTextExpression).join(', ')}]

def _crc32_of_file(file_path):
  crc = 0
  fp = open(file_path, 'rb')
  try:
    while True:
      chunk = fp.read(1024)
      if not chunk:
        break
      crc = ubinascii.crc32(chunk, crc)
  finally:
    fp.close()
  return crc

checksums = {}
for _p in paths:
  try:
    checksums[_encode_text(_p)] = _crc32_of_file(_p)
  except Exception:
    pass
_emit_ok(checksums)
'''),
        timeout: _longTimeout,
      );
      if (value is! Map) {
        throw const BoardFileProtocolException(
          'Checksum response is not a map',
        );
      }
      for (final entry in value.entries) {
        final checksum = entry.value;
        if (checksum is num) {
          result[decodeBoardFileText(entry.key.toString())] =
              checksum.toInt() & 0xFFFFFFFF;
        }
      }
    }
    return result;
  }

  Future<dynamic> _runJsonValue(
    String python, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final output = await runPythonOnActiveDevice(
      ref,
      python,
      timeout: timeout,
      runningOperationId: 'board-file',
    );
    String? line;
    for (final candidate in output.split('\n').map((line) => line.trim())) {
      if (candidate.startsWith(_resultMarker)) {
        line = candidate;
      }
    }
    if (line == null) {
      // Detect MemoryError in device output and invalidate cache so next
      // probe picks a smaller chunk size.
      if (output.contains('MemoryError') ||
          output.contains('memory allocation failed')) {
        _cachedFreeHeap = 0;
        AppLog.w('transfer', 'MemoryError detected; invalidating heap cache');
      }
      throw BoardFileProtocolException(
        'Missing board file result marker. Output: ${output.length <= 240 ? output : '${output.substring(0, 240)}...'}',
      );
    }

    final decoded = jsonDecode(line.substring(_resultMarker.length));
    if (decoded is! Map<String, dynamic>) {
      throw const BoardFileProtocolException('Board response is not a map');
    }
    if (decoded['ok'] != true) {
      final error = _decodeError(decoded);
      // Also check for MemoryError in the error string itself.
      if (error.contains('MemoryError') ||
          error.contains('memory allocation failed')) {
        _cachedFreeHeap = 0;
        AppLog.w(
          'transfer',
          'MemoryError in error response; invalidating heap cache',
        );
      }
      throw BoardFileBackendException(error);
    }
    return decoded['value'];
  }

  static const _simpleBoilerplate = '''
try:
  import ujson as json
except ImportError:
  import json
try:
  import uos as os
except ImportError:
  import os
import ubinascii

def _decode_text(value):
  return ubinascii.a2b_base64(value).decode()

def _encode_text(value):
  if isinstance(value, bytes):
    data = value
  else:
    data = value.encode()
  return ubinascii.b2a_base64(data).decode().strip()

def _emit_ok(value):
  print(__PYRITE_MARKER__ + json.dumps({'ok': True, 'value': value}))

def _emit_error(exc):
  try:
    name = type(exc).__name__
  except Exception:
    name = 'Exception'
  print(__PYRITE_MARKER__ + json.dumps({
    'ok': False,
    'error_b64': _encode_text(name + ': ' + str(exc)),
  }))
''';

  String _wrapSimplePython(String body) {
    final indentedBody = body
        .trim()
        .split('\n')
        .map((line) => line.isEmpty ? line : '  $line')
        .join('\n');

    final marker = jsonEncode(_resultMarker);
    final boilerplate = _simpleBoilerplate.replaceAll(
      '__PYRITE_MARKER__',
      marker,
    );

    return '''
$boilerplate

_PYRITE_MARKER = $marker

try:
$indentedBody
except Exception as _pyrite_exc:
  _emit_error(_pyrite_exc)
''';
  }

  List<BoardFileEntry> _parseEntries(dynamic value) {
    if (value is! List) {
      throw const BoardFileProtocolException(
        'File list response is not a list',
      );
    }
    return value.map((entry) {
      if (entry is! Map) {
        throw const BoardFileProtocolException('File list item is not a map');
      }
      final type = entry['type'] == 'folder'
          ? BoardFileEntryType.folder
          : BoardFileEntryType.file;
      final rawSize = entry['size'];
      final rawMtime = entry['mtime'];
      final size = rawSize is num && rawSize >= 0 ? rawSize.toInt() : null;
      final mtime = rawMtime is num && rawMtime > 0 ? rawMtime.toInt() : null;
      return BoardFileEntry(
        path: _entryText(entry, 'path'),
        name: _entryText(entry, 'name'),
        type: type,
        size: type == BoardFileEntryType.folder ? null : size,
        modifiedSeconds: type == BoardFileEntryType.folder ? null : mtime,
      );
    }).toList();
  }

  String _entryText(Map<dynamic, dynamic> entry, String key) {
    final encoded = entry['${key}_b64'];
    if (encoded != null) {
      try {
        return decodeBoardFileText(encoded.toString());
      } on FormatException catch (error) {
        throw BoardFileProtocolException(
          'Invalid encoded $key in board file list: $error',
        );
      }
    }

    final value = entry[key];
    if (value == null) {
      throw BoardFileProtocolException('Missing $key in board file list item');
    }
    return value.toString();
  }

  /// Parse the raw output from a simple `_emit_ok(value)` call and return
  /// the decoded value.  Throws if the marker is missing.
  dynamic _extractValue(String raw) {
    String? line;
    for (final candidate in raw.split('\n').map((l) => l.trim())) {
      if (candidate.startsWith(_resultMarker)) {
        line = candidate;
      }
    }
    if (line == null) return null;
    final decoded = jsonDecode(line.substring(_resultMarker.length));
    if (decoded is Map<String, dynamic> && decoded['ok'] == true) {
      return decoded['value'];
    }
    return null;
  }

  String _decodeError(Map<String, dynamic> decoded) {
    final encoded = decoded['error_b64'];
    if (encoded is String) {
      try {
        return decodeBoardFileText(encoded);
      } on FormatException {
        return 'Invalid board error payload';
      }
    }
    return decoded['error']?.toString() ?? 'Unknown board error';
  }

  String _temporaryPathFor(String targetPath) {
    final parent = _boardPath.dirname(targetPath);
    final basename = _boardPath.basename(targetPath);
    final tempName = '.$basename.pyrite.tmp';
    return parent == '/' ? '/$tempName' : _boardPath.join(parent, tempName);
  }
}

// ---------------------------------------------------------------------------
// Backend provider
// ---------------------------------------------------------------------------

final boardFileBackendProvider = Provider<BoardFileBackend>(
  SerialBoardFileBackend.new,
);

// ---------------------------------------------------------------------------
// Device free space (statvfs) — shared query used by the upload pre-flight
// ---------------------------------------------------------------------------

const _freeSpaceMarker = '__PYRITE_FREE_SPACE__';

/// Result of one `os.statvfs` probe.
///
/// [reported] distinguishes "the device said it has N bytes free" from "the
/// device cannot answer", because a pre-flight check must skip in the latter
/// case instead of treating it as 0 bytes free.
class DeviceFreeSpace {
  const DeviceFreeSpace({required this.freeBytes, required this.reported});

  /// Free bytes, or `null` when unknown.
  final int? freeBytes;

  /// Whether the device actually reported a usable value.
  final bool reported;

  static const DeviceFreeSpace unknown = DeviceFreeSpace(
    freeBytes: null,
    reported: false,
  );
}

/// Queries the free space of the filesystem holding [path].
///
/// Mirrors `DeviceStatusNotifier`'s reading of `os.statvfs`: `f_frsize`/`f_bsize`
/// as the block size and `f_bavail` as the free block count. Any error,
/// missing `statvfs`, or zeroed tuple is reported as [DeviceFreeSpace.unknown]
/// so callers can degrade gracefully.
Future<DeviceFreeSpace> queryFreeSpaceBytes(
  Ref ref, {
  String path = '/',
}) async {
  try {
    final output = await runPythonOnActiveDevice(
      ref,
      _freeSpaceScript(boardFileTextExpression(path)),
      timeout: const Duration(seconds: 8),
    );
    for (final line in output.split('\n')) {
      final trimmed = line.trim();
      if (!trimmed.startsWith(_freeSpaceMarker)) continue;
      final value = int.tryParse(trimmed.substring(_freeSpaceMarker.length));
      if (value == null || value < 0) return DeviceFreeSpace.unknown;
      return DeviceFreeSpace(freeBytes: value, reported: true);
    }
  } catch (error) {
    AppLog.d('transfer', 'statvfs probe failed: $error');
  }
  return DeviceFreeSpace.unknown;
}

String _freeSpaceScript(String pathExpression) =>
    '''
try:
  import uos as os
except ImportError:
  import os
try:
  _path = _decode_text($pathExpression)
except Exception:
  _path = '/'
try:
  _st = os.statvfs(_path)
  _bsize = _st[1] if len(_st) > 1 and _st[1] > 0 else _st[0]
  if not _bsize:
    _bsize = 1
  _free = _st[3] * _bsize
except Exception:
  _free = -1
print('$_freeSpaceMarker' + str(_free))
''';

// ---------------------------------------------------------------------------
// BoardFileOps — pure file I/O operations (no BuildContext)
// ---------------------------------------------------------------------------

/// 空间预检和上传共用同一遍历规则，在私有目录和链接处停止。
Future<List<io.FileSystemEntity>> _listLocalTransferEntities(
  io.Directory root, {
  SyncIgnoreFilter? ignore,
  void Function(int ignored)? onIgnored,
}) async {
  if (!isSafeLocalTransferPath(root.path)) return const [];
  final result = <io.FileSystemEntity>[];
  var ignored = 0;

  Future<void> visit(io.Directory directory) async {
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is io.Link || !isSafeLocalTransferPath(entity.path)) {
        ignored++;
        continue;
      }
      if (ignore != null && ignore.isIgnored(entity.path)) {
        ignored++;
        continue;
      }
      result.add(entity);
      if (entity is io.Directory) {
        if (io.FileSystemEntity.typeSync(entity.path, followLinks: false) ==
            io.FileSystemEntityType.directory) {
          await visit(entity);
        }
      }
    }
  }

  await visit(root);
  onIgnored?.call(ignored);
  return result;
}

class BoardFileOps {
  static final boardPath = path.Context(style: path.Style.posix);

  final Ref ref;

  BoardFileOps(this.ref);

  /// Canonical spelling of a path on the device.
  ///
  /// The device filesystem is POSIX whatever host the IDE runs on, and every
  /// board path is rooted. Callers do not always spell one that way: a
  /// traceback can print `//lib/x.py` or a bare `main.py`, and an archive entry
  /// can carry `./` or `..` segments. Collapsing all of them onto the same
  /// rooted form is what lets device probes, file-tree paths and the local
  /// mirror agree on which file they mean.
  static String normalizePath(String filePath) {
    final slashed = filePath.replaceAll('\\', '/');
    final rooted = slashed.startsWith('/') ? slashed : '/$slashed';
    return boardPath.normalize(rooted);
  }

  String normalizeBoardPath(String filePath) => normalizePath(filePath);

  bool isBoardPathInside(String childPath, String parentPath) {
    final child = normalizeBoardPath(childPath);
    final parent = normalizeBoardPath(parentPath);
    return child == parent || boardPath.isWithin(parent, child);
  }

  Future<List<BoardFileEntry>> getFileList({String path = "/"}) async {
    return ref.read(boardFileBackendProvider).listDirectory(path: path);
  }

  Future<String> getFileContent(String path) async {
    return ref.read(boardFileBackendProvider).readTextFile(path);
  }

  Future<Uint8List> getFileBytes(String path) async {
    return ref.read(boardFileBackendProvider).readFileBytes(path);
  }

  Future<Uint8List> getFileBytesWithProgress(
    String sourcePath, {
    required String currentFile,
    required int index,
    required int totalFiles,
  }) async {
    final backend = ref.read(boardFileBackendProvider);
    final progress = ref.read(fileTransferProgressProvider.notifier);
    progress.startFile(
      file: currentFile,
      index: index,
      totalFiles: totalFiles,
      bytesTotal: 0,
    );
    return backend.readFileBytes(sourcePath, onProgress: progress.updateBytes);
  }

  Future<void> writeFile(String targetPath, String content) async {
    await ref.read(boardFileBackendProvider).writeTextFile(targetPath, content);
  }

  Future<void> writeFileBytes(
    String targetPath,
    List<int> bytes, {
    void Function(int sent, int total)? onProgress,
  }) async {
    await ref
        .read(boardFileBackendProvider)
        .writeFileBytes(targetPath, bytes, onProgress: onProgress);
  }

  Future<void> writeFileBytesWithProgress(
    String targetPath,
    List<int> bytes, {
    required String currentFile,
    required int index,
    required int totalFiles,
  }) async {
    final backend = ref.read(boardFileBackendProvider);
    final progress = ref.read(fileTransferProgressProvider.notifier);
    progress.startFile(
      file: currentFile,
      index: index,
      totalFiles: totalFiles,
      bytesTotal: bytes.length,
    );
    await backend.writeFileBytes(
      targetPath,
      bytes,
      onProgress: progress.updateBytes,
    );
    progress.updateBytes(bytes.length, bytes.length);
  }

  Future<void> deleteFile(String path) async {
    await ref.read(boardFileBackendProvider).deleteFile(path);
  }

  Future<void> deleteFolder(String path) async {
    await ref.read(boardFileBackendProvider).deleteFolder(path);
  }

  Future<void> rename(String path, String newName) async {
    await ref.read(boardFileBackendProvider).rename(path, newName);
  }

  Future<void> move(String oldPath, String newPath) async {
    await ref.read(boardFileBackendProvider).move(oldPath, newPath);
  }

  Future<void> createFolder(String path) async {
    await ref.read(boardFileBackendProvider).createFolder(path);
  }

  Future<List<BoardFileEntry>> lisFolderRecursive({
    String path = "/",
    bool includeMetadata = false,
  }) async {
    return ref
        .read(boardFileBackendProvider)
        .listTree(path: path, includeMetadata: includeMetadata);
  }

  Future<bool> boardFolderExists(String folderPath) async {
    try {
      await getFileList(path: folderPath);
      return true;
    } catch (error) {
      // "Missing" and "the board did not answer" are different problems, but
      // this call can only report a bool — so the distinction goes to the log.
      AppLog.d(
        'board',
        'folder probe failed, reporting absent path=$folderPath',
        error: error,
      );
      return false;
    }
  }

  Future<bool> boardPathExistsAny(String targetPath) async {
    try {
      await ref.read(boardFileBackendProvider).pathExists(targetPath);
      return true;
    } catch (error) {
      AppLog.d(
        'board',
        'path probe failed, reporting absent path=$targetPath',
        error: error,
      );
      return false;
    }
  }

  Future<void> deleteBoardPathAny(String targetPath) async {
    final exists = await boardPathExistsAny(targetPath);
    if (!exists) return;
    try {
      await deleteFolder(targetPath);
    } catch (folderError) {
      // Folder delete first, file delete second: if the fallback also fails
      // the caller sees that error, but the first one explains why.
      AppLog.d(
        'board',
        'folder delete failed, retrying as a file path=$targetPath',
        error: folderError,
      );
      await deleteFile(targetPath);
    }
  }

  /// 无法确认目录内容时按受保护处理。普通文件不能直接递归列举，先从父目录确认类型。
  Future<bool> boardPathContainsProjectPrivate(String targetPath) async {
    if (isProjectPrivatePath(targetPath)) return true;
    final target = normalizeBoardPath(targetPath);
    try {
      final siblings = await getFileList(path: boardPath.dirname(target));
      final item = siblings
          .where((e) => normalizeBoardPath(e.path) == target)
          .firstOrNull;
      if (item == null) return true;
      if (!item.isFolder) return false;
      final entries = await lisFolderRecursive(path: target);
      return entries.any((entry) => isProjectPrivatePath(entry.path));
    } catch (error) {
      AppLog.d('board', '无法确认板端目录内容 $targetPath', error: error);
      return true;
    }
  }

  /// 覆盖前只清理普通内容，保留私有目录及所有祖先；检查失败时不允许覆盖。
  Future<bool> prepareBoardFolderOverwrite(String targetPath) async {
    if (isProjectPrivatePath(targetPath)) return false;
    final List<BoardFileEntry> entries;
    try {
      entries = await lisFolderRecursive(path: targetPath);
    } catch (error) {
      AppLog.w(
        'board',
        'cannot list folder for overwrite path=$targetPath',
        error: error,
      );
      return false;
    }
    final normalizedTarget = normalizeBoardPath(targetPath);
    if (normalizedTarget == '/') return false;
    final privateFiles = <String>{};
    for (final entry in entries) {
      final normalized = normalizeBoardPath(entry.path);
      if (!boardPath.isWithin(normalizedTarget, normalized) ||
          normalized != entry.path) {
        return false;
      }
      if (isProjectPrivatePath(normalized)) privateFiles.add(normalized);
    }
    if (privateFiles.isEmpty) {
      await deleteFolder(normalizedTarget);
      return true;
    }

    final protectedFolders = <String>{normalizedTarget};
    for (final privatePath in privateFiles) {
      var current = privatePath;
      while (current != normalizedTarget && current != '/') {
        final parent = boardPath.dirname(current);
        protectedFolders.add(parent);
        if (parent == current) break;
        current = parent;
      }
    }

    for (final entry in entries) {
      if (entry.isFolder) continue;
      final normalized = normalizeBoardPath(entry.path);
      if (isProjectPrivatePath(normalized)) continue;
      await deleteFile(normalized);
    }
    final folders =
        entries
            .where((entry) => entry.isFolder)
            .map((entry) => normalizeBoardPath(entry.path))
            .toSet()
            .toList()
          ..sort(
            (a, b) =>
                boardPath.split(b).length.compareTo(boardPath.split(a).length),
          );
    for (final folder in folders) {
      if (isProjectPrivatePath(folder) || protectedFolders.contains(folder)) {
        continue;
      }
      await deleteFolder(folder);
    }
    return true;
  }

  /// Free bytes reported by the device for [path], or `null` when unavailable.
  Future<int?> freeSpaceBytes({String path = '/'}) async {
    return ref.read(boardFileBackendProvider).freeSpaceBytes(path: path);
  }

  /// CRC-32 checksums of board files, keyed by board path.
  ///
  /// Missing or unreadable files are omitted; an empty map also covers a
  /// device that cannot compute checksums, so callers skip the optimization
  /// and transfer instead of failing the transfer.
  Future<Map<String, int>> boardFileHashes(Iterable<String> paths) async {
    final all = paths.toList();
    if (all.isEmpty) return const {};
    try {
      return await ref.read(boardFileBackendProvider).hashFiles(all);
    } catch (error) {
      AppLog.d('transfer', 'hash probe failed: $error');
      return const {};
    }
  }

  /// Runs the upload pre-flight for [requiredBytes].
  ///
  /// Returns the [SpaceBudgetResult] instead of throwing so batch callers can
  /// accumulate sizes first and report one message. When the device cannot
  /// report free space the result is [SpaceBudgetStatus.unknown] and the upload
  /// proceeds: blocking on a missing `statvfs` would make several MicroPython
  /// ports unusable.
  Future<SpaceBudgetResult> preflightUploadSpace(int requiredBytes) async {
    String translateBudget(
      I18nKey key, [
      Map<String, String> replacements = const {},
    ]) => translateWithReplacements(ref, key, replacements);
    try {
      final free = await freeSpaceBytes();
      return checkSpaceBudget(free, requiredBytes, translate: translateBudget);
    } catch (error) {
      AppLog.w('transfer', 'upload pre-flight skipped: $error');
      return checkSpaceBudget(null, requiredBytes, translate: translateBudget);
    }
  }

  /// Sums the byte sizes of the given local paths (files or directories).
  ///
  /// Directory sizes come from walking the tree, which is what the pre-flight
  /// needs before a folder upload. Unreadable entries contribute 0 rather than
  /// aborting the whole upload. When [ignore] is given, the files it covers are
  /// left out of the sum: they are never transferred, so counting them would
  /// reject a batch that actually fits.
  Future<int> localTransferSize(
    Iterable<String> localPaths, {
    SyncIgnoreFilter? ignore,
  }) async {
    var total = 0;
    for (final localPath in localPaths) {
      if (!isSafeLocalTransferPath(localPath)) continue;
      final type = await io.FileSystemEntity.type(localPath);
      if (type == io.FileSystemEntityType.directory) {
        final entities = await _listLocalTransferEntities(
          io.Directory(localPath),
          ignore: ignore,
        );
        for (final entity in entities) {
          if (entity is! io.File) continue;
          try {
            total += await entity.length();
          } catch (error) {
            // Skipping the size understates the transfer: the free-space
            // preflight then passes when it should not.
            AppLog.d(
              'board',
              'size of ${entity.path} unavailable, left out of the total',
              error: error,
            );
          }
        }
      } else if (type == io.FileSystemEntityType.file) {
        try {
          total += await io.File(localPath).length();
        } catch (error) {
          AppLog.d(
            'board',
            'size of $localPath unavailable, left out of the total',
            error: error,
          );
        }
      }
    }
    return total;
  }
}

// ---------------------------------------------------------------------------
// BoardTransfer — folder upload/download orchestration
// ---------------------------------------------------------------------------

class BoardTransfer {
  static final _boardPath = path.Context(style: path.Style.posix);

  final Ref ref;
  final BoardFileOps _ops;

  BoardTransfer(this.ref, this._ops);

  /// Uploads a local directory tree to [remotePath].
  ///
  /// [cancel] is checked at every file boundary (never inside a write) so a
  /// cancelled folder upload stops before the next file starts and leaves the
  /// REPL in its normal prompt state: no CTRL-C or transaction abort is needed.
  ///
  /// Files whose board copy already holds the same bytes (same size and
  /// CRC-32) are skipped; the return value is how many files were skipped so
  /// batch callers can fold it into their own skipped counters.
  ///
  /// [ignore] is the workspace's `.pyrsyncignore` filter. Matching files are
  /// never read, never written and their directories are never created, which
  /// is what keeps a `build/` or `node_modules/` tree off the board. The
  /// directory walk stops at an ignored directory instead of descending into
  /// it, so the scan cost drops too.
  Future<int> uploadFolder(
    String localPath,
    String remotePath, {
    FileTransferCancelToken? cancel,
    bool preflightSpace = true,
    SyncIgnoreFilter? ignore,
  }) async {
    if (!isSafeLocalTransferPath(localPath) ||
        isProjectPrivatePath(remotePath)) {
      AppLog.w(
        'transfer',
        'skipped folder upload from private or linked source $localPath',
      );
      return 0;
    }
    final dir = io.Directory(localPath);
    final entities = await _listUploadEntities(dir, ignore);
    // 不依赖宿主文件系统的目录枚举顺序，保证上传进度与重试顺序一致。
    final files = entities.whereType<io.File>().toList(growable: false)
      ..sort((a, b) => a.path.compareTo(b.path));
    final createdDirs = <String>{};
    ref
        .read(fileTransferProgressProvider.notifier)
        .start(
          direction: FileTransferDirection.upload,
          scope: FileTransferScope.folder,
          totalFiles: files.length,
          message: translateWithReplacements(
            ref,
            I18nKey.fileTransferPrepareUploadFolder,
          ),
        );

    final alreadyUploaded = await _boardFilesAlreadyIdentical(
      files,
      localPath,
      remotePath,
    );

    if (preflightSpace) {
      var totalBytes = 0;
      for (final file in files) {
        final relativePath = path
            .relative(file.path, from: localPath)
            .replaceAll('\\', '/');
        if (alreadyUploaded.contains(
          _boardTargetPath(remotePath, relativePath),
        )) {
          continue;
        }
        try {
          totalBytes += await file.length();
        } catch (error) {
          AppLog.d(
            'board',
            'size of ${file.path} unavailable, left out of the upload total',
            error: error,
          );
        }
      }
      final budget = await _ops.preflightUploadSpace(totalBytes);
      if (budget.status == SpaceBudgetStatus.insufficient) {
        ref.read(fileTransferProgressProvider.notifier).fail(budget.message);
        throw InsufficientDeviceSpaceException(budget);
      }
    }

    await _ensureBoardFolder(remotePath, createdDirs);

    for (final entity in entities) {
      if (entity is! io.Directory) continue;
      final relativePath = path
          .relative(entity.path, from: localPath)
          .replaceAll('\\', '/');
      await _ensureBoardFolder(
        _boardPath.join(remotePath, relativePath),
        createdDirs,
      );
    }

    // Per-file progress lines were removed here: a project with a few hundred
    // files produced a few hundred output-panel entries per sync, each one
    // repainting the panel, and none of them said anything the summary at the
    // end does not. Failures still log individually through the transfer ops.
    final cycle = Stopwatch()..start();
    var skipped = 0;
    var uploadedBytes = 0;
    for (var i = 0; i < files.length; i++) {
      throwIfTransferCancelled(cancel);
      final entity = files[i];
      if (!isSafeLocalTransferPath(entity.path)) {
        AppLog.w(
          'transfer',
          'skipped file that became private or linked: ${entity.path}',
        );
        skipped++;
        continue;
      }
      final relativePath = path
          .relative(entity.path, from: localPath)
          .replaceAll('\\', '/');
      final remoteEntityPath = _boardPath.join(remotePath, relativePath);
      final parentDir = _boardPath.dirname(remoteEntityPath);
      if (!createdDirs.contains(parentDir)) {
        await _ensureBoardFolder(parentDir, createdDirs);
      }
      if (alreadyUploaded.contains(
        _boardTargetPath(remotePath, relativePath),
      )) {
        skipped++;
        continue;
      }
      final bytes = await entity.readAsBytes();
      uploadedBytes += bytes.length;
      await _ops.writeFileBytesWithProgress(
        remoteEntityPath,
        bytes,
        currentFile: entity.path,
        index: i + 1,
        totalFiles: files.length,
      );
    }
    AppLog.i(
      'transfer',
      'folder upload $localPath -> $remotePath '
          'dirs=${createdDirs.length} files=${files.length} '
          'uploaded=${files.length - skipped} skipped=$skipped '
          'bytes=${AppLog.humanBytes(uploadedBytes)} '
          'elapsed=${cycle.elapsedMilliseconds}ms',
    );
    return skipped;
  }

  String _boardTargetPath(String remotePath, String relativePath) =>
      _ops.normalizeBoardPath(_boardPath.join(remotePath, relativePath));

  /// Lists [root] depth-first, dropping everything [ignore] covers.
  ///
  /// `Directory.list(recursive: true)` cannot prune: it yields every entry
  /// below a directory before the caller can decide, so a `node_modules/` or
  /// `.git/` tree would still be walked in full. This walk checks each entry
  /// before descending, which is what makes the ignore list cheap as well as
  /// correct. Symlinks are not followed, matching `scanLocalWorkspace`.
  Future<List<io.FileSystemEntity>> _listUploadEntities(
    io.Directory root,
    SyncIgnoreFilter? ignore,
  ) async {
    var ignored = 0;
    final result = await _listLocalTransferEntities(
      root,
      ignore: ignore,
      onIgnored: (count) => ignored = count,
    );
    if (ignored > 0) {
      AppLog.d('transfer', 'ignored $ignored entries while scanning upload');
    }
    return result;
  }

  /// Board paths whose content already equals the local file (same size and
  /// CRC-32).
  ///
  /// Only same-size pairs are hashed, because identical content implies
  /// identical length. An empty set means "cannot compare" (destination not
  /// listed, checksums unsupported, ...) and the upload proceeds unchanged.
  Future<Set<String>> _boardFilesAlreadyIdentical(
    List<io.File> files,
    String localPath,
    String remotePath,
  ) async {
    final boardSizes = <String, int>{};
    try {
      for (final entry in await _ops.lisFolderRecursive(
        path: remotePath,
        includeMetadata: true,
      )) {
        if (!entry.isFolder && entry.size != null) {
          boardSizes[entry.path] = entry.size!;
        }
      }
    } catch (error) {
      // The destination may not exist yet -- normal on a first upload. But a
      // listing that fails for any other reason also lands here, and then
      // every file is re-sent instead of being skipped, so keep the reason.
      AppLog.d(
        'transfer',
        'cannot list $remotePath, nothing to compare against',
        error: error,
      );
      return const {};
    }
    if (boardSizes.isEmpty) return const {};

    final localChecksums = <String, int>{};
    for (final file in files) {
      final relativePath = path
          .relative(file.path, from: localPath)
          .replaceAll('\\', '/');
      final boardPath = _boardTargetPath(remotePath, relativePath);
      final boardSize = boardSizes[boardPath];
      if (boardSize == null) continue;
      try {
        if (!isSafeLocalTransferPath(file.path)) continue;
        final bytes = await file.readAsBytes();
        if (bytes.length != boardSize) continue;
        localChecksums[boardPath] = crc32OfBytes(bytes);
      } on io.FileSystemException {
        // Unreadable locally; the upload itself will report it as before.
      }
    }
    if (localChecksums.isEmpty) return const {};

    final boardChecksums = await _ops.boardFileHashes(localChecksums.keys);
    return {
      for (final entry in localChecksums.entries)
        if (boardChecksums[entry.key] == entry.value) entry.key,
    };
  }

  Future<void> _ensureBoardFolder(
    String folderPath,
    Set<String> createdDirs,
  ) async {
    final normalized = _ops.normalizeBoardPath(folderPath);
    if (normalized == '/') return;

    var current = '/';
    for (final part in _boardPath.split(normalized)) {
      if (part.isEmpty || part == '/') continue;
      current = current == '/'
          ? _boardPath.join('/', part)
          : _boardPath.join(current, part);
      if (createdDirs.contains(current)) continue;

      try {
        await _ops.createFolder(current);
      } catch (error) {
        if (!await _ops.boardFolderExists(current)) {
          AppLog.w('transfer', 'could not create dir $current: $error');
          rethrow;
        }
      }
      createdDirs.add(current);
    }
  }

  /// Downloads a board directory tree to [localPath].
  ///
  /// [cancel] is checked before each file so cancelling stops the loop at a
  /// clean boundary; the in-flight file is always completed first.
  ///
  /// Files whose local copy already holds the same bytes (same size and
  /// CRC-32) are skipped; the return value is how many files were skipped so
  /// batch callers can fold it into their own skipped counters.
  Future<int> downloadFolder(
    String remotePath,
    String localPath, {
    FileTransferCancelToken? cancel,
  }) async {
    if (!isSafeLocalTransferPath(localPath) ||
        isProjectPrivatePath(remotePath)) {
      AppLog.w(
        'transfer',
        'skipped folder download into private or linked destination $localPath',
      );
      return 0;
    }
    final items = await _ops.lisFolderRecursive(
      path: remotePath,
      includeMetadata: true,
    );
    String localPathFor(BoardFileEntry item) {
      final relativePath = _boardPath
          .relative(item.path, from: remotePath)
          .replaceAll('\\', '/');
      return path.join(localPath, relativePath);
    }

    final folders = <BoardFileEntry>[];
    final files = <BoardFileEntry>[];
    for (final item in items) {
      final destination = localPathFor(item);
      if (!_boardPath.isWithin(remotePath, item.path) ||
          item.path.contains(r'\') ||
          item.path.contains(':') ||
          isProjectPrivatePath(item.path) ||
          !path.isWithin(localPath, destination) ||
          !isSafeLocalTransferPath(destination)) {
        continue;
      }
      if (item.isFolder) {
        folders.add(item);
      } else {
        files.add(item);
      }
    }
    ref
        .read(fileTransferProgressProvider.notifier)
        .start(
          direction: FileTransferDirection.download,
          scope: FileTransferScope.folder,
          totalFiles: files.length,
          message: translateWithReplacements(
            ref,
            I18nKey.fileTransferPrepareDownloadFolder,
          ),
        );

    final alreadyDownloaded = await _localFilesAlreadyIdentical(
      files,
      remotePath,
      localPath,
    );

    final localDir = io.Directory(localPath);
    if (!await localDir.exists()) {
      await localDir.create(recursive: true);
    }

    for (final item in folders) {
      final localItemPath = localPathFor(item);
      if (!isSafeLocalTransferPath(localItemPath)) continue;
      await io.Directory(localItemPath).create(recursive: true);
    }

    var skipped = 0;
    var downloadedBytes = 0;
    final cycle = Stopwatch()..start();
    for (var i = 0; i < files.length; i++) {
      throwIfTransferCancelled(cancel);
      final item = files[i];
      final localItemPath = localPathFor(item);
      if (!isSafeLocalTransferPath(localItemPath)) {
        skipped++;
        continue;
      }
      if (alreadyDownloaded.contains(localItemPath)) {
        skipped++;
        continue;
      }
      final bytes = await _ops.getFileBytesWithProgress(
        item.path,
        currentFile: item.path,
        index: i + 1,
        totalFiles: files.length,
      );
      if (!isSafeLocalTransferPath(localItemPath)) {
        skipped++;
        continue;
      }
      downloadedBytes += bytes.length;
      final file = io.File(localItemPath);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
    }
    AppLog.i(
      'transfer',
      'folder download $remotePath -> $localPath '
          'dirs=${folders.length} files=${files.length} '
          'downloaded=${files.length - skipped} skipped=$skipped '
          'bytes=${AppLog.humanBytes(downloadedBytes)} '
          'elapsed=${cycle.elapsedMilliseconds}ms',
    );
    return skipped;
  }

  /// Local paths whose content already equals the board file (same size and
  /// CRC-32), keyed by local target path so the download loop can skip them.
  ///
  /// Empty when nothing can be compared (no metadata, checksums unsupported).
  Future<Set<String>> _localFilesAlreadyIdentical(
    List<BoardFileEntry> files,
    String remotePath,
    String localPath,
  ) async {
    final localChecksums = <String, int>{};
    final localPathsByBoardPath = <String, String>{};
    for (final item in files) {
      if (item.size == null) continue;
      final relativePath = _boardPath
          .relative(item.path, from: remotePath)
          .replaceAll('\\', '/');
      final localItemPath = path.join(localPath, relativePath);
      try {
        if (isProjectPrivatePath(item.path) ||
            isProjectPrivatePath(localItemPath) ||
            !isSafeLocalTransferPath(localItemPath)) {
          continue;
        }
        final file = io.File(localItemPath);
        if (!await file.exists()) continue;
        final bytes = await file.readAsBytes();
        if (bytes.length != item.size) continue;
        localChecksums[item.path] = crc32OfBytes(bytes);
        localPathsByBoardPath[item.path] = localItemPath;
      } on io.FileSystemException {
        continue;
      }
    }
    if (localChecksums.isEmpty) return const {};

    final boardChecksums = await _ops.boardFileHashes(localChecksums.keys);
    return {
      for (final entry in localChecksums.entries)
        if (boardChecksums[entry.key] == entry.value)
          localPathsByBoardPath[entry.key]!,
    };
  }
}

// ---------------------------------------------------------------------------
// Board utilities
// ---------------------------------------------------------------------------

Future<List<TreeNode<FileSystemItem>>> buildBoardFileListItems(
  List<BoardFileEntry> entries, {
  FileSortMode sortMode = FileSortMode.byName,
}) async {
  final items = <TreeNode<FileSystemItem>>[];
  for (final entry in entries) {
    if (entry.isFolder) {
      items.add(
        TreeNode(
          id: entry.path,
          data: FolderItem(entry.name),
          canLoadChildren: true,
        ),
      );
    } else {
      items.add(TreeNode(id: entry.path, data: FileItem(entry.name)));
    }
  }
  items.sort(
    (a, b) => compareFileTreeEntries(
      firstIsFolder: a.data is FolderItem,
      firstName: a.data.name,
      secondIsFolder: b.data is FolderItem,
      secondName: b.data.name,
      mode: sortMode,
    ),
  );
  return items;
}

Future<io.File> getLocalFile(String boardFilePath) async {
  final supportDir = path.join(
    (await getApplicationSupportDirectory()).path,
    "temporary_board_files",
  );
  final relativePath = boardMirrorRelativePath(boardFilePath);
  final file = io.File(path.join(supportDir, relativePath));
  await file.create(recursive: true, exclusive: false);
  return file;
}

/// Name of the directory that mirrors board files onto this machine.
const String boardMirrorDirectoryName = 'temporary_board_files';

/// Path of a board file inside the local mirror, relative to the mirror root.
///
/// The board path is normalised first so that a caller holding a doubled-slash
/// or unrooted spelling still maps onto the same mirror file the file tree
/// writes. The result never has a leading separator: `path.join` treats an
/// absolute part as a new root, which would put the mirror outside the support
/// directory.
String boardMirrorRelativePath(String boardFilePath) =>
    BoardFileOps.normalizePath(boardFilePath).split("/").skip(1).join("/");

/// Removes mirrored board files that no persisted tab refers to.
///
/// Every downloaded or opened board file lands under
/// `temporary_board_files/` and nothing ever removed one, so the directory
/// grew with every session and kept stale copies of board files the user had
/// long since replaced. Entries named by [keepRelativePaths] are preserved
/// because restoring a board tab reopens exactly that mirror file; everything
/// else was written by an earlier session and is re-downloadable on demand.
///
/// Returns the number of files and directories deleted, or 0 when the mirror
/// does not exist or held nothing stale.
Future<int> pruneBoardMirrorDirectory({
  required Set<String> keepRelativePaths,
  String? supportDirectoryPath,
}) async {
  final root =
      supportDirectoryPath ?? (await getApplicationSupportDirectory()).path;
  final mirror = io.Directory(path.join(root, boardMirrorDirectoryName));
  if (!await mirror.exists()) return 0;

  final rootPrefix = mirror.path.endsWith(io.Platform.pathSeparator)
      ? mirror.path
      : '${mirror.path}${io.Platform.pathSeparator}';
  var removed = 0;

  // Deepest-first so a directory is only considered once its children are
  // gone, which is what lets the empty-prune below see the final state.
  final entries = await mirror
      .list(recursive: true, followLinks: false)
      .toList();
  entries.sort((a, b) => b.path.length.compareTo(a.path.length));

  for (final entity in entries) {
    final relative = entity.path.startsWith(rootPrefix)
        ? entity.path.substring(rootPrefix.length)
        : entity.path;
    final normalized = relative.replaceAll(io.Platform.pathSeparator, '/');
    if (entity is io.File && keepRelativePaths.contains(normalized)) {
      continue;
    }
    if (entity is io.Directory &&
        _mirrorDirectoryHasKeptFile(relative, keepRelativePaths)) {
      continue;
    }
    try {
      await entity.delete(recursive: true);
      if (entity is io.File) removed++;
    } on io.FileSystemException catch (error) {
      // A file the editor still holds open can refuse deletion on Windows;
      // leaving one entry behind is better than failing the whole cleanup.
      AppLog.w('transfer', 'prune could not delete $entity: $error');
    }
  }
  return removed;
}

bool _mirrorDirectoryHasKeptFile(
  String relative,
  Set<String> keepRelativePaths,
) {
  final prefix = relative.replaceAll(io.Platform.pathSeparator, '/');
  return keepRelativePaths.any(
    (kept) => kept == prefix || kept.startsWith('$prefix/'),
  );
}

// ---------------------------------------------------------------------------
// Board filesystem mount
// ---------------------------------------------------------------------------

const _ensureFilesystemMountedScript = r'''
import os

def _fs_ready():
  try:
    s = os.statvfs('/')
    return bool(s[0] and s[2])
  except Exception:
    return False

def _mount_flashbdev():
  try:
    import flashbdev
    b = flashbdev.bdev
    if isinstance(b, (list, tuple)):
      b = b[0]
  except Exception:
    return

  candidates = [b]
  try:
    candidates.append(os.VfsLfs2(b))
  except Exception:
    pass

  for candidate in candidates:
    try:
      os.mount(candidate, '/')
      return
    except Exception:
      pass

if not _fs_ready():
  _mount_flashbdev()
print('FS_READY' if _fs_ready() else 'FS_NOT_READY')
''';

Future<void> ensureBoardFilesystemMountedOnce(Ref ref) async {
  try {
    final output = await runPythonOnActiveDevice(
      ref,
      _ensureFilesystemMountedScript,
      timeout: const Duration(seconds: 5),
    );
    if (output.contains('FS_NOT_READY')) {
      AppLog.w('transfer', 'board filesystem is not ready after mount attempt');
    }
  } catch (error) {
    AppLog.d('transfer', 'board filesystem mount check failed: $error');
  }
}
