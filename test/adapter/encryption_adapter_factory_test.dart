import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/src/adapter/encryption_adapter_factory.dart';
import 'package:native_file_encryption/src/adapter/mobile/mobile_encryption_adapter.dart';
import 'package:native_file_encryption/src/adapter/windows/windows_encryption_adapter.dart';

void main() {
  group('[$EncryptionAdapterFactory]', () {
    final List<int> testKey = List.generate(32, (i) => i);

    group('getAdapter', () {
      test('returns WindowsEncryptionAdapter when platform is Windows', () {
        debugDefaultTargetPlatformOverride = .windows;

        final adapter = EncryptionAdapterFactory().getAdapter(testKey);
        expect(adapter, isA<WindowsEncryptionAdapter>());

        debugDefaultTargetPlatformOverride = null;
      });

      test('returns MobileEncryptionAdapter when platform is Android', () {
        debugDefaultTargetPlatformOverride = .android;

        final adapter = EncryptionAdapterFactory().getAdapter(testKey);
        expect(adapter, isA<MobileEncryptionAdapter>());

        debugDefaultTargetPlatformOverride = null;
      });

      test('returns MobileEncryptionAdapter when platform is ios', () {
        debugDefaultTargetPlatformOverride = .iOS;

        final adapter = EncryptionAdapterFactory().getAdapter(testKey);
        expect(adapter, isA<MobileEncryptionAdapter>());

        debugDefaultTargetPlatformOverride = null;
      });
    });
  });
}
