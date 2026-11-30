import 'dart:typed_data';

import 'aes_native.dart';

class NativeAesContextFactory {
  // Lazy and per isolate: the DLL is opened once in each isolate that uses it. If opening fails, the next access
  // tries again.
  static final AesNative _native = AesNative();

  const NativeAesContextFactory();

  AesContext create(Uint8List key) => _native.createContext(key);
}
