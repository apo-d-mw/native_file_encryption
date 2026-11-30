import 'package:flutter/material.dart';

// The benchmark itself lives in integration_test/ and runs through `flutter drive`, see README.md. This app is only
// the host that flutter drive launches.
void main() {
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('native_file_encryption benchmark: run it with flutter drive'))),
    ),
  );
}
