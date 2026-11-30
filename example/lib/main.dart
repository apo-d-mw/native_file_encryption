import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:native_file_encryption/native_file_encryption.dart';

void main() {
  runApp(const ExampleApp());
}

class ExampleApp extends StatefulWidget {
  const ExampleApp({super.key});

  @override
  State<ExampleApp> createState() => _ExampleAppState();
}

class _ExampleAppState extends State<ExampleApp> {
  // A real app generates the key once and keeps it in the platform keystore (see the README).
  final EncryptionServiceInterface _service = EncryptionService(
    secretKey: List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  );
  final TextEditingController _controller = TextEditingController(text: 'Hello, native_file_encryption!');
  final List<String> _lines = [];
  bool _running = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('native_file_encryption')),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                TextField(
                  controller: _controller,
                  decoration: const InputDecoration(labelText: 'Plain text'),
                ),
                FilledButton(onPressed: _running ? null : _runDemo, child: const Text('Run demo')),
                Expanded(
                  child: ListView.separated(
                    itemCount: _lines.length,
                    separatorBuilder: (_, _) => const Divider(),
                    itemBuilder: (_, int index) => SelectableText(_lines[index]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _runDemo() async {
    setState(() {
      _running = true;
      _lines.clear();
    });
    try {
      await _demoStrings(_controller.text);
      await _demoFiles(_controller.text);
    } finally {
      setState(() => _running = false);
    }
  }

  Future<void> _demoStrings(String text) async {
    final String? cipherText = _valueOf('encryptString', await _service.encryptString(text));
    if (cipherText == null) return;
    _log('encryptString (base64):\n$cipherText');

    final String? decrypted = _valueOf('decryptString', await _service.decryptString(cipherText));
    if (decrypted == null) return;
    _log('decryptString:\n$decrypted');

    // Flipping one bit of the authentication tag makes decryption fail.
    final List<int> tampered = base64.decode(cipherText);
    tampered[tampered.length - 1] ^= 1;
    final EncryptionResult<String> result = await _service.decryptString(base64.encode(tampered));
    _log(switch (result) {
      EncryptionSuccess() => 'Tampered input unexpectedly decrypted.',
      EncryptionFailure(:final type) => 'decryptString with tampered input:\nEncryptionFailure (${type.name})',
    });
  }

  Future<void> _demoFiles(String text) async {
    final Directory directory = await Directory.systemTemp.createTemp('nfe_example_');
    String path(String name) => '${directory.path}${Platform.pathSeparator}$name';
    try {
      // Bytes in memory to an encrypted file, and back.
      final String dataFile = path('data.nfe');
      if (!_succeeded('encryptDataToFile', await _service.encryptDataToFile(utf8.encode(text), dataFile))) return;
      _log('encryptDataToFile: wrote ${await File(dataFile).length()} bytes');

      final List<int>? data = _valueOf('decryptFileToData', await _service.decryptFileToData(dataFile));
      if (data == null) return;
      _log('decryptFileToData:\n${utf8.decode(data)}');

      // decryptData reads the same chunked bytes from memory, for example an entry of a zip archive.
      final Uint8List chunked = await File(dataFile).readAsBytes();
      final Uint8List? fromMemory = _valueOf('decryptData', await _service.decryptData(chunked));
      if (fromMemory == null) return;
      _log('decryptData (chunked, from memory):\n${utf8.decode(fromMemory)}');

      // File to file, without holding the whole file in memory.
      final String plainFile = path('plain.txt');
      final String encryptedFile = path('plain.txt.nfe');
      final String decryptedFile = path('decrypted.txt');
      await File(plainFile).writeAsString(text);
      if (!_succeeded('encryptFile', await _service.encryptFile(plainFile, encryptedFile))) return;
      if (!_succeeded('decryptFile', await _service.decryptFile(encryptedFile, decryptedFile))) return;
      _log('encryptFile and decryptFile:\n${await File(decryptedFile).readAsString()}');
    } finally {
      await directory.delete(recursive: true);
    }
  }

  T? _valueOf<T>(String step, EncryptionResult<T> result) {
    switch (result) {
      case EncryptionSuccess(:final value):
        return value;
      case EncryptionFailure():
        _logFailure(step, result);
        return null;
    }
  }

  bool _succeeded(String step, EncryptionResult<void> result) {
    if (result is EncryptionFailure<void>) {
      _logFailure(step, result);
      return false;
    }
    return true;
  }

  void _logFailure(String step, EncryptionFailure<Object?> failure) {
    _log('$step failed: ${failure.type.name}\n${failure.error}');
  }

  void _log(String line) {
    if (!mounted) return;
    setState(() => _lines.add(line));
  }
}
