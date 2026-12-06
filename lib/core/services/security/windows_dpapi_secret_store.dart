import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:pyrite_ide/core/services/security/file_secret_store.dart';

/// `DATA_BLOB` from `wincrypt.h`.
final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

typedef _CryptTransform =
    int Function(
      Pointer<_DataBlob>,
      Pointer<Utf16>,
      Pointer<_DataBlob>,
      Pointer<Void>,
      Pointer<Void>,
      int,
      Pointer<_DataBlob>,
    );
typedef _LocalFree = int Function(Pointer<Void>);

/// Windows DPAPI encryption, in process, without a prompt.
///
/// The key is derived by the OS from the logged-in user's credentials, so the
/// ciphertext a leaked `secrets/` file holds is useless outside that profile.
/// `CRYPTPROTECT_UI_FORBIDDEN` keeps a corrupted profile or a service context
/// from blocking the UI thread with a dialog nobody can answer.
class DpapiCipher {
  DpapiCipher({DynamicLibrary? crypt32, DynamicLibrary? kernel32})
    : _crypt32 = crypt32 ?? DynamicLibrary.open('crypt32.dll'),
      _kernel32 = kernel32 ?? DynamicLibrary.open('kernel32.dll');

  static const _uiForbidden = 0x1;

  final DynamicLibrary _crypt32;
  final DynamicLibrary _kernel32;

  late final _CryptTransform _protect = _crypt32
      .lookupFunction<
        Int32 Function(
          Pointer<_DataBlob>,
          Pointer<Utf16>,
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          Uint32,
          Pointer<_DataBlob>,
        ),
        _CryptTransform
      >('CryptProtectData');

  late final _CryptTransform _unprotect = _crypt32
      .lookupFunction<
        Int32 Function(
          Pointer<_DataBlob>,
          Pointer<Utf16>,
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          Uint32,
          Pointer<_DataBlob>,
        ),
        _CryptTransform
      >('CryptUnprotectData');

  late final _LocalFree _localFree = _kernel32
      .lookupFunction<IntPtr Function(Pointer<Void>), _LocalFree>('LocalFree');

  Uint8List protect(Uint8List plain) => _transform(plain, _protect, 'protect');

  Uint8List unprotect(Uint8List cipher) =>
      _transform(cipher, _unprotect, 'unprotect');

  Uint8List _transform(
    Uint8List input,
    _CryptTransform operation,
    String name,
  ) {
    if (input.isEmpty) return Uint8List(0);

    final inBlob = calloc<_DataBlob>();
    final outBlob = calloc<_DataBlob>();
    final buffer = malloc<Uint8>(input.length);
    try {
      buffer.asTypedList(input.length).setAll(0, input);
      inBlob.ref
        ..cbData = input.length
        ..pbData = buffer;

      final ok = operation(
        inBlob,
        // No description or entropy: the description would be stored next to
        // the ciphertext and is guessable, so it adds nothing over the
        // per-profile key.
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _uiForbidden,
        outBlob,
      );
      if (ok == 0) {
        throw StateError('Crypt$name failed');
      }
      return Uint8List.fromList(
        outBlob.ref.pbData.asTypedList(outBlob.ref.cbData),
      );
    } finally {
      if (outBlob.ref.pbData != nullptr) _localFree(outBlob.ref.pbData.cast());
      calloc.free(inBlob);
      calloc.free(outBlob);
      malloc.free(buffer);
    }
  }
}

/// DPAPI-backed secrets, stored as base64 ciphertext files.
class WindowsDpapiSecretStore extends FileSecretStore {
  WindowsDpapiSecretStore({super.directory, DpapiCipher? cipher})
    : _cipher = cipher ?? _openCipher();

  /// Opening `crypt32.dll` on a non-Windows host would throw inside a
  /// constructor that a mis-selected backend reaches by accident; failing with
  /// an explicit message is easier to read in a log.
  static DpapiCipher _openCipher() {
    if (!Platform.isWindows) {
      throw UnsupportedError('DPAPI is only available on Windows');
    }
    return DpapiCipher();
  }

  final DpapiCipher _cipher;

  @override
  String encodeValue(String value) =>
      base64.encode(_cipher.protect(Uint8List.fromList(utf8.encode(value))));

  @override
  String decodeValue(String content) {
    try {
      return utf8.decode(_cipher.unprotect(base64.decode(content)));
    } catch (error) {
      // A DPAPI blob only decrypts for the profile that made it; a copied
      // profile or a rebuilt Windows install makes it unreadable, and that has
      // to read as "no stored secret" rather than as a crash.
      throw FormatException('unreadable DPAPI secret: $error');
    }
  }
}
