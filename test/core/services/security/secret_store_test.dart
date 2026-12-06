import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/security/file_secret_store.dart';
import 'package:pyrite_ide/core/services/security/secret_store.dart';
import 'package:pyrite_ide/core/services/security/windows_dpapi_secret_store.dart';

void main() {
  group('InMemorySecretStore', () {
    test('round-trips a value and deletes it', () async {
      final store = InMemorySecretStore();
      expect(await store.read('webrepl.password'), isNull);

      await store.write('webrepl.password', 'hunter2');
      expect(await store.read('webrepl.password'), 'hunter2');

      await store.write('webrepl.password', null);
      expect(await store.read('webrepl.password'), isNull);
    });

    test('delete removes an entry', () async {
      final store = InMemorySecretStore({'git.credentials': '{}'});
      await store.delete('git.credentials');
      expect(await store.read('git.credentials'), isNull);
    });
  });

  group('FileSecretStore', () {
    late Directory directory;
    late FileSecretStore store;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('pyrite-secret-store');
      store = FileSecretStore(directory: () async => directory);
    });

    tearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    test('round-trips a value through a file', () async {
      await store.write('webrepl.password', 'pa ss\nword');
      expect(await store.read('webrepl.password'), 'pa ss\nword');

      // One file per key, named by the encoded key rather than the raw one.
      final files = directory.listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      expect(files.single.uri.pathSegments.last, isNot(contains('webrepl')));
    });

    test('reading a missing key returns null', () async {
      expect(await store.read('never-written'), isNull);
    });

    test('write null and delete remove the entry', () async {
      await store.write('a', '1');
      await store.write('a', null);
      expect(await store.read('a'), isNull);

      await store.write('b', '2');
      await store.delete('b');
      expect(await store.read('b'), isNull);
    });

    test('a corrupted entry reads as absent instead of throwing', () async {
      await store.write('broken', 'value');
      final file = directory.listSync().whereType<File>().single;
      await file.writeAsString('%%%not-base64%%%');
      expect(await store.read('broken'), isNull);
    });
  });

  group('WindowsDpapiSecretStore on ${Platform.operatingSystem}', () {
    late Directory directory;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('pyrite-dpapi-store');
    });

    tearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    test(
      'round-trips a value through DPAPI',
      () async {
        final store = WindowsDpapiSecretStore(directory: () async => directory);
        const secret = 'a passphrase with spaces, ümlauts and "quotes"';

        await store.write('git.credentials', secret);
        expect(await store.read('git.credentials'), secret);

        final content = await directory
            .listSync()
            .whereType<File>()
            .single
            .readAsString();
        expect(content, isNot(contains('passphrase')));
      },
      skip: Platform.isWindows ? null : 'DPAPI is Windows-only',
    );

    test(
      'deleting removes the ciphertext file',
      () async {
        final store = WindowsDpapiSecretStore(directory: () async => directory);
        await store.write('git.credentials', 'token');
        await store.delete('git.credentials');
        expect(await store.read('git.credentials'), isNull);
        expect(directory.listSync().whereType<File>(), isEmpty);
      },
      skip: Platform.isWindows ? null : 'DPAPI is Windows-only',
    );

    test(
      'ciphertext is not the plaintext',
      () async {
        final cipher = DpapiCipher();
        final plain = 'webrepl-password-value';
        final encrypted = cipher.protect(Uint8List.fromList(plain.codeUnits));
        expect(encrypted, isNotEmpty);
        expect(String.fromCharCodes(encrypted), isNot(contains(plain)));
        expect(String.fromCharCodes(cipher.unprotect(encrypted)), plain);
      },
      skip: Platform.isWindows ? null : 'DPAPI is Windows-only',
    );
  });
}
