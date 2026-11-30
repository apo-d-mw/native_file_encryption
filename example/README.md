# native_file_encryption_example

Minimal app that uses a random in-memory key to:

- encrypt a string and decrypt it again,
- show the `EncryptionFailure` returned for tampered input,
- encrypt to a file and decrypt it again with the file methods.

Runs on Android, iOS, macOS and Windows:

```
flutter run
```

The package download from pub.dev doesn't include the platform folders. Run `flutter create .` in this folder first,
or clone the repository.
