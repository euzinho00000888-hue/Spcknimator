import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'native.dart';

/// Preferências do app, guardadas em settings.json.
class AppSettings extends ChangeNotifier {
  AppSettings._();
  static final AppSettings instance = AppSettings._();

  /// Ligado = editor igual ao da versão original (1.2).
  /// Desligado = editor Modern (novo).
  bool legacy = false;

  /// Borracha: tamanho em pixels do palco, dureza e força (0..1).
  double eraserSize = 40;
  double eraserHardness = 0.8;
  double eraserStrength = 1;

  Timer? _timer;

  Future<File> _file() async => File('${await Native.filesDir()}/settings.json');

  Future<void> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      legacy = j['legacy'] == true;
      eraserSize = (j['eraserSize'] as num?)?.toDouble() ?? eraserSize;
      eraserHardness = (j['eraserHardness'] as num?)?.toDouble() ?? eraserHardness;
      eraserStrength = (j['eraserStrength'] as num?)?.toDouble() ?? eraserStrength;
      notifyListeners();
    } catch (_) {
      // arquivo ruim: usa os padrões
    }
  }

  Future<void> _save() async {
    try {
      final f = await _file();
      await f.writeAsString(
        jsonEncode({
          'legacy': legacy,
          'eraserSize': eraserSize,
          'eraserHardness': eraserHardness,
          'eraserStrength': eraserStrength,
        }),
        flush: true,
      );
    } catch (_) {
      // sem permissão ou disco cheio: a preferência vale só nesta sessão
    }
  }

  /// Muda uma preferência, avisa a tela e grava (com pequena espera).
  void update(void Function() change) {
    change();
    notifyListeners();
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 300), _save);
  }
}
