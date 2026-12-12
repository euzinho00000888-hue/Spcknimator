import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'models.dart';
import 'native.dart';
import 'render.dart';
import 'store.dart';
import 'zip.dart';

typedef Progress = void Function(double value);

const _maxAtlas = 8192;
const _pad = 2;

class _Box {
  final int w, h;
  int x = 0, y = 0;
  _Box(this.w, this.h);
}

/// Empacotamento em prateleiras; devolve o tamanho final do atlas.
(int, int) _pack(List<_Box> boxes) {
  var area = 0, widest = 0;
  for (final b in boxes) {
    area += (b.w + _pad) * (b.h + _pad);
    widest = math.max(widest, b.w + _pad * 2);
  }
  var width = 256;
  while (width < _maxAtlas && (width < widest || width * width < area * 1.15)) {
    width *= 2;
  }
  final order = [...boxes]..sort((a, b) => b.h.compareTo(a.h));
  var x = _pad, y = _pad, row = 0;
  for (final b in order) {
    if (x + b.w + _pad > width) {
      x = _pad;
      y += row + _pad;
      row = 0;
    }
    b.x = x;
    b.y = y;
    x += b.w + _pad;
    row = math.max(row, b.h);
  }
  final height = y + row + _pad;
  if (width < widest || height > _maxAtlas) {
    throw Exception('O atlas passaria de $_maxAtlas px. Reduza a escala ou os frames.');
  }
  return (width, height);
}

Future<Uint8List> _compose(int w, int h, void Function(ui.Canvas) draw) async {
  final rec = ui.PictureRecorder();
  draw(ui.Canvas(rec));
  final picture = rec.endRecording();
  final img = await picture.toImage(w, h);
  picture.dispose();
  final bytes = await pngBytes(img);
  img.dispose();
  return bytes;
}

class _Trimmed extends _Box {
  final ui.Image image;
  final ui.Rect src;
  final Uint8List pixels;
  _Trimmed(this.image, this.src, this.pixels) : super(src.width.toInt(), src.height.toInt());
}

/// Recorta a área transparente e devolve também os pixels recortados (para comparar).
Future<(ui.Rect, Uint8List)> _trim(ui.Image img) async {
  final data = (await img.toByteData())!.buffer.asUint8List();
  final w = img.width, h = img.height;
  var minX = w, minY = h, maxX = -1, maxY = -1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (data[(y * w + x) * 4 + 3] != 0) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }
  if (maxX < 0) {
    minX = minY = 0;
    maxX = maxY = 0;
  }
  final rw = maxX - minX + 1, rh = maxY - minY + 1;
  final out = Uint8List(rw * rh * 4);
  for (var y = 0; y < rh; y++) {
    final from = ((y + minY) * w + minX) * 4;
    out.setRange(y * rw * 4, (y + 1) * rw * 4, data, from);
  }
  return (ui.Rect.fromLTWH(minX.toDouble(), minY.toDouble(), rw.toDouble(), rh.toDouble()), out);
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _xml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// Nome "animação0000" de cada frame, seguindo os rótulos da timeline.
List<String> _frameNames(Project p) {
  final count = <String, int>{};
  var current = p.name;
  return [
    for (var f = 0; f < p.length; f++)
      () {
        current = p.labels[f] ?? current;
        final n = count[current] ?? 0;
        count[current] = n + 1;
        return '$current${n.toString().padLeft(4, '0')}';
      }()
  ];
}

/// Atlas de frames prontos: atlas.png + atlas.xml (Sparrow) + atlas.json.
Future<Uint8List> exportAtlas(
    Project p, Map<String, ui.Image> images, double scale, Progress progress) async {
  final w = math.max(1, (p.width * scale).round()), h = math.max(1, (p.height * scale).round());
  final unique = <_Trimmed>[];
  final perFrame = <_Trimmed>[];
  final byHash = <int, List<_Trimmed>>{};
  try {
    for (var f = 0; f < p.length; f++) {
      final img = await renderFrame(p, images, f.toDouble(), outW: w, outH: h);
      final (rect, pixels) = await _trim(img);
      var hash = Object.hash(rect.width, rect.height, pixels.length);
      for (var i = 0; i < pixels.length; i += 97) {
        hash = Object.hash(hash, pixels[i]);
      }
      final bucket = byHash.putIfAbsent(hash, () => []);
      _Trimmed? found;
      for (final t in bucket) {
        // mesmo desenho na mesma posição do palco
        if (t.src == rect && _same(t.pixels, pixels)) found = t;
      }
      if (found == null) {
        found = _Trimmed(img, rect, pixels);
        bucket.add(found);
        unique.add(found);
      } else {
        img.dispose();
      }
      perFrame.add(found);
      progress((f + 1) / p.length * 0.8);
    }

    final (aw, ah) = _pack(unique);
    final png = await _compose(aw, ah, (c) {
      for (final t in unique) {
        c.drawImageRect(t.image, t.src,
            ui.Rect.fromLTWH(t.x.toDouble(), t.y.toDouble(), t.src.width, t.src.height), ui.Paint());
      }
    });

    final names = _frameNames(p);
    final xml = StringBuffer('<?xml version="1.0" encoding="utf-8"?>\n')
      ..writeln('<TextureAtlas imagePath="atlas.png">');
    final frames = <String, dynamic>{};
    for (var i = 0; i < p.length; i++) {
      final t = perFrame[i];
      final ox = t.src.left.toInt(), oy = t.src.top.toInt();
      xml.writeln('  <SubTexture name="${_xml(names[i])}" x="${t.x}" y="${t.y}" '
          'width="${t.w}" height="${t.h}" frameX="${-ox}" frameY="${-oy}" '
          'frameWidth="$w" frameHeight="$h"/>');
      frames[names[i]] = {
        'frame': {'x': t.x, 'y': t.y, 'w': t.w, 'h': t.h},
        'rotated': false,
        'trimmed': true,
        'spriteSourceSize': {'x': ox, 'y': oy, 'w': t.w, 'h': t.h},
        'sourceSize': {'w': w, 'h': h},
        'duration': 1000 / p.fps,
      };
    }
    xml.writeln('</TextureAtlas>');
    progress(1);
    return zipStore({
      'atlas.png': png,
      'atlas.xml': utf8.encode(xml.toString()),
      'atlas.json': utf8.encode(const JsonEncoder.withIndent(' ').convert({
        'frames': frames,
        'meta': {
          'app': 'Spcknimator',
          'image': 'atlas.png',
          'size': {'w': aw, 'h': ah},
          'scale': '$scale',
          'frameRate': p.fps,
        },
      })),
    });
  } finally {
    for (final t in unique) {
      t.image.dispose();
    }
  }
}

/// Atlas de textura no formato do Adobe Animate:
/// Animation.json + spritemap1.json + spritemap1.png.
Future<Uint8List> exportSpritemap(
    Project p, Map<String, ui.Image> images, Progress progress) async {
  final used = <Asset>[];
  for (final a in p.assets) {
    final inUse = p.layers.any((l) => l.keys.values.any((k) => k.assetId == a.id));
    if (inUse && images.containsKey(a.id)) used.add(a);
  }
  if (used.isEmpty) throw Exception('Nada para exportar: nenhuma imagem na timeline.');

  final names = {for (var i = 0; i < used.length; i++) used[i].id: i.toString().padLeft(4, '0')};
  final boxes = [for (final a in used) _Box(a.width, a.height)];
  final (w, h) = _pack(boxes);
  final png = await _compose(w, h, (c) {
    for (var i = 0; i < used.length; i++) {
      c.drawImage(
          images[used[i].id]!, ui.Offset(boxes[i].x.toDouble(), boxes[i].y.toDouble()), ui.Paint());
    }
  });
  progress(0.4);

  // todas as camadas de cada frame já com pai, pivô e interpolação aplicados
  final baked = <Map<String, Mat>>[];
  final bakedAsset = <Map<String, String>>[];
  for (var f = 0; f < p.length; f++) {
    final items = p.itemsAt(f.toDouble()).where((i) => i.opacity > 0.01 && names.containsKey(i.asset.id));
    baked.add({for (final i in items) i.layer.id: i.matrix});
    bakedAsset.add({for (final i in items) i.layer.id: names[i.asset.id]!});
  }

  final outLayers = <Map<String, dynamic>>[];
  if (p.labels.isNotEmpty) {
    final starts = {0, ...p.labels.keys.where((f) => f < p.length)}.toList()..sort();
    outLayers.add({
      'LN': 'labels',
      'FR': [
        for (var i = 0; i < starts.length; i++)
          {
            if (p.labels[starts[i]] != null) 'N': p.labels[starts[i]],
            'I': starts[i],
            'DU': (i + 1 < starts.length ? starts[i + 1] : p.length) - starts[i],
            'E': <dynamic>[],
          }
      ],
    });
  }

  // no formato da Adobe a primeira camada é a da frente
  for (final l in p.layers.reversed) {
    final frames = <Map<String, dynamic>>[];
    String? last;
    for (var f = 0; f < p.length; f++) {
      final m = baked[f][l.id];
      final elements = m == null
          ? <dynamic>[]
          : [
              {
                'ASI': {
                  'N': bakedAsset[f][l.id],
                  'M3D': [m.a, m.b, 0, 0, m.c, m.d, 0, 0, 0, 0, 1, 0, m.tx, m.ty, 0, 1],
                }
              }
            ];
      final key = jsonEncode(elements);
      if (key == last) {
        frames.last['DU'] = (frames.last['DU'] as int) + 1;
      } else {
        frames.add({'I': f, 'DU': 1, 'E': elements});
        last = key;
      }
    }
    outLayers.add({'LN': l.name, 'FR': frames});
  }

  final animation = {
    'AN': {
      'N': p.name,
      'SN': p.name,
      'TL': {'L': outLayers},
    },
    'SD': {'S': <dynamic>[]},
    'MD': {'FRT': p.fps},
  };
  final sprites = {
    'ATLAS': {
      'SPRITES': [
        for (var i = 0; i < used.length; i++)
          {
            'SPRITE': {
              'name': names[used[i].id],
              'x': boxes[i].x,
              'y': boxes[i].y,
              'w': boxes[i].w,
              'h': boxes[i].h,
              'rotated': false,
            }
          }
      ]
    },
    'meta': {
      'app': 'Spcknimator',
      'version': '1.0',
      'image': 'spritemap1.png',
      'format': 'RGBA8888',
      'size': {'w': w, 'h': h},
      'resolution': '1',
    },
  };
  progress(1);
  return zipStore({
    'Animation.json': utf8.encode(jsonEncode(animation)),
    'spritemap1.json': utf8.encode(jsonEncode(sprites)),
    'spritemap1.png': png,
  });
}

/// Sequência de PNGs em um ZIP.
Future<Uint8List> exportPngSequence(
    Project p, Map<String, ui.Image> images, double scale, Progress progress) async {
  final w = math.max(1, (p.width * scale).round()), h = math.max(1, (p.height * scale).round());
  final files = <String, List<int>>{};
  for (var f = 0; f < p.length; f++) {
    final img = await renderFrame(p, images, f.toDouble(), outW: w, outH: h);
    files['frame_${f.toString().padLeft(4, '0')}.png'] = await pngBytes(img);
    img.dispose();
    progress((f + 1) / p.length);
  }
  return zipStore(files);
}

/// MP4 (H.264) gravado pelo MediaCodec do Android. Devolve o caminho do arquivo.
Future<String> exportMp4(
    Project p, Map<String, ui.Image> images, double scale, Progress progress) async {
  var s = scale;
  final longest = math.max(p.width, p.height) * s;
  if (longest > 1920) s *= 1920 / longest;
  int even(double v) => math.max(64, (v / 2).round() * 2);
  final w = even(p.width * s), h = even(p.height * s);
  final path = '${(await Store.tempDir()).path}/video.mp4';
  // MP4 não tem transparência
  final bg = (p.bg >>> 24) == 0 ? 0xFFFFFFFF : p.bg;
  await Native.videoStart(path, w, h, p.fps);
  try {
    for (var f = 0; f < p.length; f++) {
      final img = await renderFrame(p, images, f.toDouble(), outW: w, outH: h, background: bg);
      final data = (await img.toByteData())!;
      img.dispose();
      await Native.videoFrame(data.buffer.asUint8List());
      progress((f + 1) / p.length);
    }
    await Native.videoFinish();
  } catch (_) {
    await Native.videoCancel();
    rethrow;
  }
  return path;
}

Future<bool> saveBytes(List<int> bytes, String name, String mime) async {
  final f = File('${(await Store.tempDir()).path}/$name');
  await f.writeAsBytes(bytes);
  return Native.saveFile(f.path, name, mime);
}

String safeName(String s) {
  final clean = s.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  return clean.isEmpty ? 'animacao' : clean;
}

/// Arquivo próprio do app: projeto + imagens. false = cancelado.
Future<bool> saveSpck(Project p) async => saveBytes(
    await Store.backup(p), '${safeName(p.name)}.spck', 'application/octet-stream');
