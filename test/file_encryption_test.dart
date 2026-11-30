import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/native_file_encryption.dart';
import 'package:native_file_encryption/src/adapter/encryption_adapter_interface.dart';
import 'package:native_file_encryption/src/adapter/mobile/mobile_encryption_adapter.dart';
import 'package:native_file_encryption/src/adapter/windows/windows_encryption_adapter.dart';
import 'package:native_file_encryption/src/failure_classification.dart';
import 'package:native_file_encryption/src/file/file_encryption.dart';
import 'package:native_file_encryption/src/file/segment_cipher.dart';

/// Known-answer files in test/fixtures/file_format, all with key 00 01 .. 1F and segment size 4096. Plaintext byte
/// `i` is `i % 251`.
///
/// - `tink_<n>.nfe`: written by Google Tink (Python package `tink` 1.x, which wraps Tink's C++ implementation), as
///   `prefix | Tink AES-GCM-HKDF streaming ciphertext`, with the prefix as associated data.
/// - `fixed_<n>.nfe`: salt 00 01 .. 1F and nonce prefix 64 65 .. 6A, written by an independent Python implementation
///   of doc/file_format.md and verified to decrypt with Tink.
const _fixtures = 'test/fixtures/file_format';
const _segmentSize = 4096;

/// From golden_vector_test.dart: the in-memory format, written by the implementation that predates this package.
const _legacyPlain = 'AwoRGB8mLTQ7QklQV15lbHN6gYiPlp2kq7K5wMfO1dzj6vH4/wYNFBsiKTA3PkVMU1phaG92fYSLkpmgp661vA==';
const _legacyCipher =
    'ygdoRmqQFHulYNo1dQVqyCpB/p7iE9Iw6W1xHnxYL+cpV0r02cXigVvEE5fN9AvncOuHCXw2xGwd1MPDkoHfiiqtsg1NLuCBPaQE12fgUeA0l1MOQ+ppXo+0BEU=';

final _testKey = List<int>.generate(32, (i) => i);

Uint8List _plaintext(int length) => Uint8List.fromList(List<int>.generate(length, (i) => i % 251));

Matcher _failsWith(EncryptionFailureType type) =>
    throwsA(predicate((Object e) => classifyFailure(e) == type, 'error classified as ${type.name}'));

/// Returns the salt and nonce prefix of the `fixed_*` vectors for the 256 calls, and 0 for the rest (temporary file
/// names).
class _FixedRandom implements Random {
  final List<int> _bytes = [...List<int>.generate(32, (i) => i), ...List<int>.generate(7, (i) => 100 + i)];
  int _next = 0;

  @override
  int nextInt(int max) => max == 256 ? _bytes[_next++] : 0;

  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;
}

class _ReadOnlyResults implements SegmentCipher {
  final SegmentCipher _inner;

  _ReadOnlyResults(this._inner);

  @override
  Future<Uint8List> encrypt(Uint8List nonce, Uint8List plaintext) async =>
      (await _inner.encrypt(nonce, plaintext)).asUnmodifiableView();

  @override
  Future<Uint8List> decrypt(Uint8List nonce, Uint8List ciphertextAndTag) async =>
      (await _inner.decrypt(nonce, ciphertextAndTag)).asUnmodifiableView();

  @override
  void dispose() => _inner.dispose();
}

void main() {
  final adapters =
      <
        String,
        (EncryptionAdapterInterface Function([List<int>? key]), FileEncryption Function({Random? random}), Object?)
      >{
        'mobile': (
          ([List<int>? key]) => MobileEncryptionAdapter(key: key ?? _testKey),
          ({Random? random}) =>
              MobileEncryptionAdapter(key: _testKey).createFileEncryption(segmentSize: _segmentSize, random: random),
          null,
        ),
        'windows': (
          ([List<int>? key]) => WindowsEncryptionAdapter(key: key ?? _testKey),
          ({Random? random}) =>
              WindowsEncryptionAdapter(key: _testKey).createFileEncryption(segmentSize: _segmentSize, random: random),
          Platform.isWindows ? null : 'Windows CNG is only available on Windows',
        ),
      };

  late Directory temp;

  setUp(() async => temp = await Directory.systemTemp.createTemp('nfe_file_test'));
  tearDown(() async => temp.delete(recursive: true));

  String path(String name) => '${temp.path}${Platform.pathSeparator}$name';

  Future<String> write(String name, List<int> bytes) async {
    await File(path(name)).writeAsBytes(bytes);
    return path(name);
  }

  Future<Uint8List> fixture(String name) => File('$_fixtures/$name').readAsBytes();

  group('file encryption', () {
    for (final MapEntry(key: name, value: (create, createFiles, skip)) in adapters.entries) {
      group(name, () {
        group('decryptFile', () {
          for (final length in [0, 1, 4040, 4041, 8120, 10000]) {
            test('decrypts the $length-byte file written by Tink', () async {
              final source = await write('in.nfe', await fixture('tink_$length.nfe'));

              await create().decryptFile(source, path('out'));

              expect(await File(path('out')).readAsBytes(), equals(_plaintext(length)));
            }, skip: skip);
          }

          test('decrypts a file in the in-memory format', () async {
            final source = await write('in.enc', base64Decode(_legacyCipher));

            await create().decryptFile(source, path('out'));

            expect(await File(path('out')).readAsBytes(), equals(base64Decode(_legacyPlain)));
          }, skip: skip);

          test('replaces an existing destination', () async {
            final source = await write('in.nfe', await fixture('tink_1.nfe'));
            final destination = await write('out', [9, 9, 9, 9]);

            await create().decryptFile(source, destination);

            expect(await File(destination).readAsBytes(), equals(_plaintext(1)));
          }, skip: skip);
        });

        group('encryptFile', () {
          for (final length in [0, 10000]) {
            test('matches the $length-byte known-answer file for a fixed salt and nonce prefix', () async {
              final source = await write('in', _plaintext(length));

              await createFiles(random: _FixedRandom()).encryptFile(source, path('out.nfe'));

              expect(await File(path('out.nfe')).readAsBytes(), equals(await fixture('fixed_$length.nfe')));
            }, skip: skip);
          }

          for (final length in [0, 1, 4039, 4040, 4041, 8120, 8121, 50000]) {
            test('round-trips $length bytes with 4 KiB segments', () async {
              final source = await write('in', _plaintext(length));

              await createFiles().encryptFile(source, path('out.nfe'));
              await createFiles().decryptFile(path('out.nfe'), path('back'));

              expect(await File(path('back')).readAsBytes(), equals(_plaintext(length)));
            }, skip: skip);
          }

          test('round-trips 2.5 MiB with the default segment size', () async {
            final plaintext = _plaintext(5 * 512 * 1024);
            final source = await write('in', plaintext);

            await create().encryptFile(source, path('out.nfe'));
            await create().decryptFile(path('out.nfe'), path('back'));

            expect(await File(path('out.nfe')).length(), equals(49 + plaintext.length + 3 * 16));
            expect(await File(path('back')).readAsBytes(), equals(plaintext));
          }, skip: skip);

          test('uses a new salt and nonce prefix for every file', () async {
            final source = await write('in', _plaintext(100));

            await create().encryptFile(source, path('a.nfe'));
            await create().encryptFile(source, path('b.nfe'));

            final a = await File(path('a.nfe')).readAsBytes();
            final b = await File(path('b.nfe')).readAsBytes();
            expect(a.sublist(0, 10), equals(b.sublist(0, 10)));
            expect(a.sublist(10, 49), isNot(equals(b.sublist(10, 49))));
          }, skip: skip);

          test('leaves no temporary file behind', () async {
            final source = await write('in', _plaintext(10));

            await create().encryptFile(source, path('out.nfe'));

            expect(temp.listSync().map((e) => e.uri.pathSegments.last).toSet(), equals({'in', 'out.nfe'}));
          }, skip: skip);
        });

        group('tampering', () {
          // 20000 bytes in 4 KiB segments: 4056, 4096, 4096, 4096, 3736 ciphertext bytes after the 49-byte header.
          late Uint8List encrypted;
          const segment1 = 49 + 4056;
          const segment2 = segment1 + 4096;
          const segment3 = segment2 + 4096;

          setUp(() async {
            if (skip != null) return;
            final source = await write('plain', _plaintext(20000));
            await createFiles().encryptFile(source, path('valid.nfe'));
            encrypted = await File(path('valid.nfe')).readAsBytes();
          });

          Future<void> expectDecryptFails(List<int> bytes, EncryptionFailureType type) async {
            final source = await write('tampered.nfe', bytes);
            final destination = await write('out', [1, 2, 3]);

            await expectLater(create().decryptFile(source, destination), _failsWith(type));

            expect(await File(destination).readAsBytes(), equals([1, 2, 3]), reason: 'destination untouched');
            expect(
              temp.listSync().map((e) => e.uri.pathSegments.last).toSet(),
              equals({'plain', 'valid.nfe', 'tampered.nfe', 'out'}),
              reason: 'no temporary file left behind',
            );
            await expectLater(
              create().decryptData(Uint8List.fromList(bytes)),
              _failsWith(type),
              reason: 'decryptData fails the same way',
            );
          }

          final cases = <String, (List<int> Function(Uint8List), EncryptionFailureType)>{
            'a flipped bit in a middle segment': (
              (e) => Uint8List.fromList(e)..[segment2 + 10] ^= 1,
              EncryptionFailureType.authenticationFailed,
            ),
            'a flipped bit in the salt': (
              (e) => Uint8List.fromList(e)..[20] ^= 1,
              EncryptionFailureType.authenticationFailed,
            ),
            'a flipped bit in the nonce prefix': (
              (e) => Uint8List.fromList(e)..[45] ^= 1,
              EncryptionFailureType.authenticationFailed,
            ),
            'a different valid segment size': (
              (e) => Uint8List.fromList(e)..[7] = 0x20,
              EncryptionFailureType.authenticationFailed,
            ),
            'swapped segments': (
              (e) => [
                ...e.sublist(0, segment2),
                ...e.sublist(segment3, segment3 + 4096),
                ...e.sublist(segment2, segment3),
                ...e.sublist(segment3 + 4096),
              ],
              EncryptionFailureType.authenticationFailed,
            ),
            'a removed segment': (
              (e) => [...e.sublist(0, segment1), ...e.sublist(segment2)],
              EncryptionFailureType.authenticationFailed,
            ),
            'truncation at a segment boundary': (
              (e) => e.sublist(0, segment3),
              EncryptionFailureType.authenticationFailed,
            ),
            'truncation inside a segment': (
              (e) => e.sublist(0, e.length - 100),
              EncryptionFailureType.authenticationFailed,
            ),
            'appended bytes': ((e) => [...e, ...List<int>.filled(100, 0)], EncryptionFailureType.authenticationFailed),
            'a last segment shorter than a tag': (
              (e) => e.sublist(0, segment3 + 4096 + 10),
              EncryptionFailureType.invalidInput,
            ),
            'only the header': ((e) => e.sublist(0, 49), EncryptionFailureType.invalidInput),
            'an unknown version': ((e) => Uint8List.fromList(e)..[4] = 2, EncryptionFailureType.invalidInput),
            'a segment size out of range': (
              (e) => Uint8List.fromList(e)..[5] = 0x10,
              EncryptionFailureType.invalidInput,
            ),
          };
          for (final MapEntry(key: description, value: (tamper, type)) in cases.entries) {
            test('fails with ${type.name} on $description', () async {
              await expectDecryptFails(tamper(encrypted), type);
            }, skip: skip);
          }

          test('fails with authenticationFailed on a file in the in-memory format with a flipped bit', () async {
            await expectDecryptFails(
              Uint8List.fromList(base64Decode(_legacyCipher))..[20] ^= 1,
              EncryptionFailureType.authenticationFailed,
            );
          }, skip: skip);

          test('fails with invalidInput on a file too short for any format', () async {
            await expectDecryptFails([1, 2, 3], EncryptionFailureType.invalidInput);
          }, skip: skip);

          test('fails with authenticationFailed with a different key', () async {
            final source = await write('tampered.nfe', encrypted);
            final otherKey = List<int>.generate(32, (i) => 255 - i);

            await expectLater(
              create(otherKey).decryptFile(source, path('out')),
              _failsWith(EncryptionFailureType.authenticationFailed),
            );
          }, skip: skip);
        });

        group('decryptFileToData', () {
          for (final length in [0, 1, 4040, 4041, 8120, 10000]) {
            test('decrypts the $length-byte file written by Tink', () async {
              final source = await write('in.nfe', await fixture('tink_$length.nfe'));

              expect(await create().decryptFileToData(source), equals(_plaintext(length)));
            }, skip: skip);
          }

          test('decrypts a file in the in-memory format', () async {
            final source = await write('in.enc', base64Decode(_legacyCipher));

            expect(await create().decryptFileToData(source), equals(base64Decode(_legacyPlain)));
          }, skip: skip);

          test('decrypts what encryptFile wrote, with the default segment size', () async {
            final plaintext = _plaintext(5 * 512 * 1024);
            final source = await write('in', plaintext);
            await create().encryptFile(source, path('out.nfe'));

            expect(await create().decryptFileToData(path('out.nfe')), equals(plaintext));
          }, skip: skip);

          test('fails with authenticationFailed on a tampered segment, and writes no file', () async {
            final encrypted = Uint8List.fromList(await fixture('tink_10000.nfe'))..[6000] ^= 1;
            final source = await write('in.nfe', encrypted);

            await expectLater(
              create().decryptFileToData(source),
              _failsWith(EncryptionFailureType.authenticationFailed),
            );
            expect(temp.listSync().map((e) => e.uri.pathSegments.last).toSet(), equals({'in.nfe'}));
          }, skip: skip);

          test('fails with invalidInput on a truncated header', () async {
            final source = await write('in.nfe', (await fixture('tink_10000.nfe')).sublist(0, 60));

            await expectLater(create().decryptFileToData(source), _failsWith(EncryptionFailureType.invalidInput));
          }, skip: skip);

          test('fails with fileNotFound for a missing source', () async {
            await expectLater(
              create().decryptFileToData(path('missing')),
              _failsWith(EncryptionFailureType.fileNotFound),
            );
          }, skip: skip);
        });

        group('decryptData', () {
          for (final length in [0, 1, 4040, 4041, 8120, 10000]) {
            test('decrypts the $length-byte chunked data written by Tink', () async {
              expect(await create().decryptData(await fixture('tink_$length.nfe')), equals(_plaintext(length)));
            }, skip: skip);
          }

          test('decrypts what encryptDataToFile wrote, with the default segment size', () async {
            final plaintext = _plaintext(5 * 512 * 1024);
            await create().encryptDataToFile(plaintext, path('out.nfe'));

            expect(await create().decryptData(await File(path('out.nfe')).readAsBytes()), equals(plaintext));
          }, skip: skip);

          test('still decrypts the single-block format', () async {
            expect(await create().decryptData(base64Decode(_legacyCipher)), equals(base64Decode(_legacyPlain)));
          }, skip: skip);

          test('decrypts chunked data held in a view into a larger buffer', () async {
            final encrypted = await fixture('tink_10000.nfe');
            final larger = Uint8List(encrypted.length + 20)..setAll(10, encrypted);

            expect(
              await create().decryptData(Uint8List.sublistView(larger, 10, 10 + encrypted.length)),
              equals(_plaintext(10000)),
            );
          }, skip: skip);

          test('fails with invalidInput on a truncated header', () async {
            await expectLater(
              create().decryptData((await fixture('tink_10000.nfe')).sublist(0, 60)),
              _failsWith(EncryptionFailureType.invalidInput),
            );
          }, skip: skip);

          test('fails with authenticationFailed with a different key', () async {
            final otherKey = List<int>.generate(32, (i) => 255 - i);

            await expectLater(
              create(otherKey).decryptData(await fixture('tink_10000.nfe')),
              _failsWith(EncryptionFailureType.authenticationFailed),
            );
          }, skip: skip);
        });

        group('encryptDataToFile', () {
          for (final length in [0, 10000]) {
            test('matches the $length-byte known-answer file for a fixed salt and nonce prefix', () async {
              await createFiles(random: _FixedRandom()).encryptDataToFile(_plaintext(length), path('out.nfe'));

              expect(await File(path('out.nfe')).readAsBytes(), equals(await fixture('fixed_$length.nfe')));
            }, skip: skip);
          }

          for (final length in [1, 4040, 4041, 8121, 50000]) {
            test('round-trips $length bytes through decryptFile with 4 KiB segments', () async {
              await createFiles().encryptDataToFile(_plaintext(length), path('out.nfe'));
              await createFiles().decryptFile(path('out.nfe'), path('back'));

              expect(await File(path('back')).readAsBytes(), equals(_plaintext(length)));
            }, skip: skip);
          }

          test('replaces an existing destination and leaves no temporary file', () async {
            final destination = await write('out.nfe', [9, 9, 9]);

            await create().encryptDataToFile(_plaintext(100), destination);

            expect(await create().decryptFileToData(destination), equals(_plaintext(100)));
            expect(temp.listSync().map((e) => e.uri.pathSegments.last).toSet(), equals({'out.nfe'}));
          }, skip: skip);

          test('fails with fileNotFound for a missing destination folder', () async {
            await expectLater(
              create().encryptDataToFile(_plaintext(10), path('missing${Platform.pathSeparator}out')),
              _failsWith(EncryptionFailureType.fileNotFound),
            );
          }, skip: skip);
        });

        group('file errors', () {
          test('fails with fileNotFound for a missing source', () async {
            await expectLater(
              create().encryptFile(path('missing'), path('out')),
              _failsWith(EncryptionFailureType.fileNotFound),
            );
            await expectLater(
              create().decryptFile(path('missing'), path('out')),
              _failsWith(EncryptionFailureType.fileNotFound),
            );
          }, skip: skip);

          test('fails with fileNotFound for a missing destination folder', () async {
            final source = await write('in', [1, 2, 3]);

            await expectLater(
              create().encryptFile(source, path('missing${Platform.pathSeparator}out')),
              _failsWith(EncryptionFailureType.fileNotFound),
            );
          }, skip: skip);

          test('fails with invalidInput when source and destination are the same file', () async {
            final source = await write('in', [1, 2, 3]);

            await expectLater(create().encryptFile(source, source), _failsWith(EncryptionFailureType.invalidInput));
            await expectLater(
              create().decryptFile(source, '${temp.path}${Platform.pathSeparator}.${Platform.pathSeparator}in'),
              _failsWith(EncryptionFailureType.invalidInput),
            );
            expect(await File(source).readAsBytes(), equals([1, 2, 3]));
          }, skip: skip);
        });
      });
    }
  });

  group('[$FileEncryption]', () {
    test('accepts read-only results, as the platform channel returns them', () async {
      final adapter = MobileEncryptionAdapter(key: _testKey);
      final files = FileEncryption(
        key: Uint8List.fromList(_testKey),
        createSegmentCipher: (fileKey) => _ReadOnlyResults(adapter.createSegmentCipherForTesting(fileKey)),
        decryptInMemory: (data) async => (await adapter.decryptData(data)).asUnmodifiableView(),
        segmentSize: _segmentSize,
      );
      final source = await write('in', _plaintext(10000));
      final legacy = await write('in.enc', base64Decode(_legacyCipher));

      await files.encryptFile(source, path('out.nfe'));
      await files.decryptFile(path('out.nfe'), path('back'));
      await files.decryptFile(legacy, path('legacy'));

      expect(await File(path('back')).readAsBytes(), equals(_plaintext(10000)));
      expect(await File(path('legacy')).readAsBytes(), equals(base64Decode(_legacyPlain)));
      expect(await files.decryptFileToData(path('out.nfe')), equals(_plaintext(10000)));
      expect(await files.decryptFileToData(legacy), equals(base64Decode(_legacyPlain)));
    });
  });

  group('[$EncryptionService] file methods', () {
    test('return EncryptionSuccess and EncryptionFailure', () async {
      final service = EncryptionService(secretKey: _testKey);
      final source = await write('in', _plaintext(10));

      expect(await service.encryptFile(source, path('out.nfe')), isA<EncryptionSuccess<void>>());
      expect(await service.decryptFile(path('out.nfe'), path('back')), isA<EncryptionSuccess<void>>());
      expect(await File(path('back')).readAsBytes(), equals(_plaintext(10)));
      expect(
        await service.decryptFile(source, path('back')),
        isA<EncryptionFailure<void>>().having((f) => f.type, 'type', EncryptionFailureType.invalidInput),
      );
    });

    test('encryptDataToFile and decryptFileToData return EncryptionSuccess and EncryptionFailure', () async {
      final service = EncryptionService(secretKey: _testKey);

      expect(await service.encryptDataToFile(_plaintext(10), path('out.nfe')), isA<EncryptionSuccess<void>>());
      expect(
        await service.decryptFileToData(path('out.nfe')),
        isA<EncryptionSuccess<Uint8List>>().having((s) => s.value, 'value', equals(_plaintext(10))),
      );
      expect(
        await service.decryptFileToData(path('missing')),
        isA<EncryptionFailure<Uint8List>>().having((f) => f.type, 'type', EncryptionFailureType.fileNotFound),
      );
    });

    test('decryptData reads what encryptDataToFile wrote', () async {
      final service = EncryptionService(secretKey: _testKey);
      await service.encryptDataToFile(_plaintext(10000), path('out.nfe'));

      expect(
        await service.decryptData(await File(path('out.nfe')).readAsBytes()),
        isA<EncryptionSuccess<Uint8List>>().having((s) => s.value, 'value', equals(_plaintext(10000))),
      );
    });

    test('fail with invalidKey for an invalid key', () async {
      final service = EncryptionService(secretKey: [1, 2, 3]);
      final source = await write('in', _plaintext(10));

      expect(
        await service.encryptFile(source, path('out.nfe')),
        isA<EncryptionFailure<void>>().having((f) => f.type, 'type', EncryptionFailureType.invalidKey),
      );
      expect(
        await service.decryptFileToData(source),
        isA<EncryptionFailure<Uint8List>>().having((f) => f.type, 'type', EncryptionFailureType.invalidKey),
      );
    });
  });
}
