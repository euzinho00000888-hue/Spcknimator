import 'dart:typed_data';

import 'package:flutter/services.dart';

class PickedFile {
  final String path, name;
  PickedFile(this.path, this.name);
}

/// Ponte para o código Kotlin em android_overlay/MainActivity.kt.
class Native {
  static const _ch = MethodChannel('spcknimator');

  static Future<String> filesDir() async => (await _ch.invokeMethod<String>('filesDir'))!;

  static Future<List<PickedFile>> pickFiles(String mime, {bool multiple = true}) async {
    final res = await _ch.invokeListMethod<dynamic>(
            'pickFiles', {'mime': mime, 'multiple': multiple}) ??
        [];
    return [
      for (final m in res) PickedFile((m as Map)['path'] as String, m['name'] as String)
    ];
  }

  /// Abre o seletor "Salvar como" do Android. false = cancelado.
  static Future<bool> saveFile(String path, String name, String mime) async =>
      await _ch.invokeMethod<bool>('saveFile', {'path': path, 'name': name, 'mime': mime}) ??
      false;

  static Future<void> videoStart(String path, int w, int h, int fps) =>
      _ch.invokeMethod('videoStart', {'path': path, 'w': w, 'h': h, 'fps': fps});

  static Future<void> videoFrame(Uint8List rgba) =>
      _ch.invokeMethod('videoFrame', {'rgba': rgba});

  static Future<void> videoFinish() => _ch.invokeMethod('videoFinish');

  static Future<void> videoCancel() => _ch.invokeMethod('videoCancel');
}
