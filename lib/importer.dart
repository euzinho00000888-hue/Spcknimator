import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'models.dart';
import 'native.dart';
import 'psd.dart';
import 'render.dart';
import 'store.dart';

/// Importa imagens soltas como assets.
Future<List<Asset>> importImages(Project p) async {
  final picked = await Native.pickFiles('image/*');
  final out = <Asset>[];
  for (final f in picked) {
    final name = f.name.replaceAll(RegExp(r'\.[^.]+$'), '');
    out.add(await Store.addAsset(p, name, await File(f.path).readAsBytes()));
  }
  return out;
}

/// Recorta as peças de um spritemap (selecione o .png e o .json juntos).
/// Aceita o formato do Adobe Animate e o JSON "frames" (TexturePacker).
Future<List<Asset>> importAtlas(Project p) async {
  final picked = await Native.pickFiles('*/*');
  if (picked.isEmpty) return [];
  PickedFile? png, json;
  for (final f in picked) {
    final n = f.name.toLowerCase();
    if (n.endsWith('.png')) png = f;
    if (n.endsWith('.json') && n != 'animation.json') json = f;
  }
  if (png == null || json == null) {
    throw Exception('Selecione o PNG e o JSON do atlas juntos.');
  }
  var text = await File(json.path).readAsString();
  if (text.startsWith('﻿')) text = text.substring(1);
  final data = jsonDecode(text) as Map<String, dynamic>;

  final entries = <(String, int, int, int, int, bool)>[];
  if (data['ATLAS'] != null) {
    for (final s in (data['ATLAS'] as Map)['SPRITES'] as List) {
      final m = (s as Map)['SPRITE'] as Map;
      entries.add((
        '${m['name']}',
        (m['x'] as num).toInt(),
        (m['y'] as num).toInt(),
        (m['w'] as num).toInt(),
        (m['h'] as num).toInt(),
        m['rotated'] == true,
      ));
    }
  } else if (data['frames'] is Map) {
    for (final e in (data['frames'] as Map).entries) {
      final m = (e.value as Map)['frame'] as Map;
      final rotated = (e.value as Map)['rotated'] == true;
      final w = (m['w'] as num).toInt(), h = (m['h'] as num).toInt();
      entries.add((
        '${e.key}',
        (m['x'] as num).toInt(),
        (m['y'] as num).toInt(),
        rotated ? h : w,
        rotated ? w : h,
        rotated,
      ));
    }
  } else {
    throw Exception('JSON de atlas não reconhecido.');
  }

  final sheet = await Store.decode(await File(png.path).readAsBytes());
  final out = <Asset>[];
  for (final (name, x, y, w, h, rotated) in entries) {
    // peças giradas estão deitadas 90° no atlas: desfaz o giro
    final ow = rotated ? h : w, oh = rotated ? w : h;
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    if (rotated) {
      c.translate(0, oh.toDouble());
      c.rotate(-math.pi / 2);
    }
    c.drawImageRect(
      sheet,
      ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()),
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint(),
    );
    final picture = rec.endRecording();
    final img = await picture.toImage(math.max(1, ow), math.max(1, oh));
    picture.dispose();
    out.add(await Store.addAsset(p, name, await pngBytes(img)));
    img.dispose();
  }
  sheet.dispose();
  return out;
}

/// Cria as camadas de um PSD dentro do projeto (sem inseri-las ainda).
/// Se o PSD for maior que o palco, encolhe para caber.
Future<List<Layer>> psdLayers(Project p, PsdFile psd, int frame) async {
  final s = math.min(1.0, math.min(p.width / psd.width, p.height / psd.height));
  final dx = (p.width - psd.width * s) / 2, dy = (p.height - psd.height * s) / 2;
  final out = <Layer>[];
  for (final l in psd.layers) {
    final asset = await Store.addAsset(p, l.name, l.png);
    out.add(Layer(
      id: newId(),
      name: l.name,
      visible: l.visible,
      keys: {
        frame: Pose(
          x: dx + (l.left + l.width / 2) * s,
          y: dy + (l.top + l.height / 2) * s,
          sx: s,
          sy: s,
          opacity: l.opacity,
          assetId: asset.id,
        ),
      },
    ));
  }
  return out;
}
