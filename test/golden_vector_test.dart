import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/native_file_encryption.dart';
import 'package:native_file_encryption/src/adapter/encryption_adapter_interface.dart';
import 'package:native_file_encryption/src/adapter/mobile/mobile_encryption_adapter.dart';
import 'package:native_file_encryption/src/adapter/windows/windows_encryption_adapter.dart';
import 'package:native_file_encryption/src/failure_classification.dart';

/// Ciphertexts produced by the pre-extraction `MobileEncryptionAdapter` with [_testKey].
///
/// They pin the wire format `nonce(12) | ciphertext | tag(16)` that existing encrypted files rely on. Never
/// regenerate them with the package itself.
const _bytesPlain = 'AwoRGB8mLTQ7QklQV15lbHN6gYiPlp2kq7K5wMfO1dzj6vH4/wYNFBsiKTA3PkVMU1phaG92fYSLkpmgp661vA==';
const _bytesCipher =
    'ygdoRmqQFHulYNo1dQVqyCpB/p7iE9Iw6W1xHnxYL+cpV0r02cXigVvEE5fN9AvncOuHCXw2xGwd1MPDkoHfiiqtsg1NLuCBPaQE12fgUeA0l1MOQ+ppXo+0BEU=';
const _stringPlain = 'native_file_encryption golden vector: äöü €';
const _stringCipher =
    'T8IIFyFuQN7KShYSC72gqaExDxwr8mmnrNOLnj5sWr4oKXFgL0+wsE0PShwbCe9xrvW/c4a58zP/SyOe/wGX81lpFYkTJsa2oc4eFg==';

final _testKey = List<int>.generate(32, (i) => i);

void main() {
  final adapters = <String, (EncryptionAdapterInterface Function(), Object?)>{
    'mobile': (() => MobileEncryptionAdapter(key: _testKey), null),
    'windows': (
      () => WindowsEncryptionAdapter(key: _testKey),
      Platform.isWindows ? null : 'Windows CNG is only available on Windows',
    ),
  };

  group('golden vectors', () {
    for (final MapEntry(key: name, value: (create, skip)) in adapters.entries) {
      group(name, () {
        test('decrypts the golden byte vector', () async {
          final decrypted = await create().decryptData(base64Decode(_bytesCipher));

          expect(decrypted, equals(base64Decode(_bytesPlain)));
        }, skip: skip);

        test('decrypts the golden string vector', () async {
          final decrypted = await create().decryptString(_stringCipher);

          expect(decrypted, equals(_stringPlain));
        }, skip: skip);

        test('golden byte vector has the nonce | ciphertext | tag layout', () {
          final cipher = base64Decode(_bytesCipher);

          expect(cipher.length, equals(12 + base64Decode(_bytesPlain).length + 16));
        }, skip: skip);

        test('rejects the golden vector with a flipped tag bit', () async {
          final tampered = Uint8List.fromList(base64Decode(_bytesCipher));
          tampered[tampered.length - 1] ^= 0x01;

          await expectLater(
            create().decryptData(tampered),
            throwsA(predicate((Object e) => classifyFailure(e) == EncryptionFailureType.authenticationFailed)),
          );
        }, skip: skip);
      });
    }
  });
}
