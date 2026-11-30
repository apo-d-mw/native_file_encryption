import 'package:flutter/foundation.dart';

import 'encryption_adapter_interface.dart';
import 'mobile/mobile_encryption_adapter.dart';
import 'windows/windows_encryption_adapter.dart';

class EncryptionAdapterFactory {
  EncryptionAdapterInterface getAdapter(List<int> key) {
    return defaultTargetPlatform == TargetPlatform.windows
        ? WindowsEncryptionAdapter(key: key)
        : MobileEncryptionAdapter(key: key);
  }
}
