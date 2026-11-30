import 'package:flutter/foundation.dart';

import 'adapter/encryption_adapter_factory.dart';
import 'adapter/encryption_adapter_interface.dart';
import 'encryption_result.dart';
import 'encryption_service_interface.dart';
import 'failure_classification.dart';

/// AES-256-GCM [EncryptionServiceInterface] for the current platform.
class EncryptionService implements EncryptionServiceInterface {
  final EncryptionAdapterInterface _adapter;

  /// [secretKey] - 32-byte secret key for AES-256 encryption.
  ///
  /// The constructor never throws. If [secretKey] isn't 32 bytes long, every call returns an [EncryptionFailure] of
  /// type [EncryptionFailureType.invalidKey], whose stack trace points at this constructor call.
  EncryptionService({required List<int> secretKey, @visibleForTesting EncryptionAdapterFactory? factory})
    : _adapter = _createAdapter(factory ?? EncryptionAdapterFactory(), secretKey);

  @override
  Future<EncryptionResult<Uint8List>> decryptData(Uint8List encryptedData) =>
      _run(() => _adapter.decryptData(encryptedData));

  @override
  Future<EncryptionResult<String>> decryptString(String encryptedText) =>
      _run(() => _adapter.decryptString(encryptedText));

  @override
  Future<EncryptionResult<Uint8List>> encryptData(Uint8List data) => _run(() => _adapter.encryptData(data));

  @override
  Future<EncryptionResult<String>> encryptString(String plainText) => _run(() => _adapter.encryptString(plainText));

  @override
  Future<EncryptionResult<void>> encryptFile(String source, String destination) =>
      _run(() => _adapter.encryptFile(source, destination));

  @override
  Future<EncryptionResult<void>> decryptFile(String source, String destination) =>
      _run(() => _adapter.decryptFile(source, destination));

  @override
  Future<EncryptionResult<void>> encryptDataToFile(Uint8List data, String destination) =>
      _run(() => _adapter.encryptDataToFile(data, destination));

  @override
  Future<EncryptionResult<Uint8List>> decryptFileToData(String source) =>
      _run(() => _adapter.decryptFileToData(source));

  static EncryptionAdapterInterface _createAdapter(EncryptionAdapterFactory factory, List<int> secretKey) {
    try {
      return factory.getAdapter(secretKey);
    } catch (error, stackTrace) {
      return _FailingAdapter(error, stackTrace);
    }
  }

  static Future<EncryptionResult<T>> _run<T>(Future<T> Function() operation) async {
    try {
      return EncryptionSuccess(await operation());
    } catch (error, stackTrace) {
      return EncryptionFailure(error, stackTrace, type: classifyFailure(error));
    }
  }
}

/// Stands in for an adapter that couldn't be created, for example because the key was invalid: every call fails
/// with the error from its creation.
class _FailingAdapter extends EncryptionAdapterInterface {
  final Object _error;
  final StackTrace _stackTrace;

  _FailingAdapter(this._error, this._stackTrace);

  @override
  Future<Uint8List> decryptData(Uint8List encryptedData) => Future.error(_error, _stackTrace);

  @override
  Future<String> decryptString(String encryptedText) => Future.error(_error, _stackTrace);

  @override
  Future<Uint8List> encryptData(Uint8List data) => Future.error(_error, _stackTrace);

  @override
  Future<String> encryptString(String plainText) => Future.error(_error, _stackTrace);

  @override
  Future<void> encryptFile(String source, String destination) => Future.error(_error, _stackTrace);

  @override
  Future<void> decryptFile(String source, String destination) => Future.error(_error, _stackTrace);

  @override
  Future<void> encryptDataToFile(Uint8List data, String destination) => Future.error(_error, _stackTrace);

  @override
  Future<Uint8List> decryptFileToData(String source) => Future.error(_error, _stackTrace);
}
