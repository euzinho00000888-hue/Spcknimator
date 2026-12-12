import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'zip.dart';

/// Camada de um PSD já convertida para PNG.
class PsdLayer {
  final String name;
  final int left, top, width, height;
  final double opacity;
  final bool visible;
  final Uint8List png;
  PsdLayer(this.name, this.left, this.top, this.width, this.height, this.opacity, this.visible,
      this.png);
}

class PsdFile {
  final int width, height;
  final List<PsdLayer> layers; // índice 0 = fundo
  PsdFile(this.width, this.height, this.layers);
}

/// Lê o PSD fora da thread da interface.
Future<PsdFile> decodePsd(Uint8List bytes) => Isolate.run(() => parsePsd(bytes));

class _Reader {
  final Uint8List b;
  final ByteData d;
  int p = 0;
  _Reader(this.b) : d = ByteData.sublistView(b);

  int u8() => b[p++];
  int u16() {
    p += 2;
    return d.getUint16(p - 2);
  }

  int i16() {
    p += 2;
    return d.getInt16(p - 2);
  }

  int u32() {
    p += 4;
    return d.getUint32(p - 4);
  }

  int i32() {
    p += 4;
    return d.getInt32(p - 4);
  }

  Uint8List take(int n) {
    p += n;
    return Uint8List.sublistView(b, p - n, p);
  }

  /// Pula um bloco precedido pelo tamanho (u32).
  void skipBlock() {
    final n = u32();
    p += n;
  }

  String ascii(int n) => String.fromCharCodes(take(n));
}

class _Record {
  String name = '';
  int top = 0, left = 0, bottom = 0, right = 0;
  int opacity = 255;
  bool hidden = false;
  int section = 0; // 1/2 = pasta, 3 = fim da pasta
  final channels = <(int, int)>[]; // (id, tamanho)
  final data = <int, Uint8List>{};
  int mTop = 0, mLeft = 0, mBottom = 0, mRight = 0, mDefault = 255;
  bool hasMask = false;
}

PsdFile parsePsd(Uint8List bytes) {
  try {
    return _parse(bytes);
  } on RangeError {
    throw const FormatException('PSD incompleto ou corrompido.');
  }
}

PsdFile _parse(Uint8List bytes) {
  final r = _Reader(bytes);
  if (r.ascii(4) != '8BPS') throw const FormatException('Este arquivo não é um PSD.');
  if (r.u16() != 1) throw const FormatException('PSB não é suportado. Salve como PSD.');
  r.p += 6;
  r.u16(); // canais da imagem final
  final height = r.u32();
  final width = r.u32();
  final depth = r.u16();
  final mode = r.u16();
  if (depth != 8 || (mode != 3 && mode != 1)) {
    throw const FormatException('Use um PSD em RGB ou tons de cinza, com 8 bits por canal.');
  }
  if (width < 1 || height < 1 || width > 8192 || height > 8192) {
    throw const FormatException('PSD maior que 8192 px.');
  }
  r.skipBlock(); // paleta
  r.skipBlock(); // recursos
  const noLayers = FormatException('O PSD não tem camadas separadas.');
  if (r.u32() == 0 || r.u32() == 0) throw noLayers;

  final count = r.i16().abs();
  final records = <_Record>[];
  for (var i = 0; i < count; i++) {
    final rec = _Record()
      ..top = r.i32()
      ..left = r.i32()
      ..bottom = r.i32()
      ..right = r.i32();
    final channelCount = r.u16();
    for (var c = 0; c < channelCount; c++) {
      final id = r.i16();
      rec.channels.add((id, r.u32()));
    }
    r.p += 8; // assinatura + modo de mesclagem
    rec.opacity = r.u8();
    r.u8(); // recorte
    rec.hidden = (r.u8() & 2) != 0;
    r.u8();
    final extraLength = r.u32();
    final extraEnd = r.p + extraLength;

    final maskLength = r.u32();
    final maskEnd = r.p + maskLength;
    if (maskLength >= 18) {
      rec.mTop = r.i32();
      rec.mLeft = r.i32();
      rec.mBottom = r.i32();
      rec.mRight = r.i32();
      rec.mDefault = r.u8();
      rec.hasMask = (r.u8() & 2) == 0; // bit 1 = máscara desligada
    }
    r.p = maskEnd;
    final rangesLength = r.u32();
    r.p += rangesLength;

    final nameLength = r.u8();
    rec.name = r.ascii(nameLength);
    r.p += (4 - (nameLength + 1) % 4) % 4;

    while (r.p + 12 <= extraEnd) {
      final signature = r.ascii(4);
      if (signature != '8BIM' && signature != '8B64') break;
      final key = r.ascii(4);
      final length = r.u32();
      final next = r.p + length + (length & 1);
      if (key == 'luni') {
        final n = r.u32();
        rec.name = String.fromCharCodes([for (var c = 0; c < n; c++) r.u16()])
            .replaceAll('\u0000', '');
      } else if (key == 'lsct' || key == 'lsdk') {
        rec.section = r.u32();
      }
      r.p = next;
    }
    r.p = extraEnd;
    records.add(rec);
  }

  for (final rec in records) {
    for (final (id, length) in rec.channels) {
      rec.data[id] = r.take(length);
    }
  }

  // de cima para baixo, para a pasta vir antes do conteúdo
  final layers = <PsdLayer>[];
  final groups = <(bool, double)>[(true, 1.0)];
  for (final rec in records.reversed) {
    final (parentVisible, parentOpacity) = groups.last;
    final visible = parentVisible && !rec.hidden;
    final opacity = parentOpacity * rec.opacity / 255;
    if (rec.section == 1 || rec.section == 2) {
      groups.add((visible, opacity));
    } else if (rec.section == 3) {
      if (groups.length > 1) groups.removeLast();
    } else {
      final layer = _toLayer(rec, mode == 1, visible, opacity);
      if (layer != null) layers.add(layer);
    }
  }
  if (layers.isEmpty) throw noLayers;
  return PsdFile(width, height, layers.reversed.toList());
}

(int, int) _size(int w, int h) {
  if (w > 16000 || h > 16000 || w * h > 64000000) {
    throw const FormatException('O PSD tem uma camada grande demais.');
  }
  return (math.max(0, w), math.max(0, h));
}

PsdLayer? _toLayer(_Record rec, bool gray, bool visible, double opacity) {
  final (w, h) = _size(rec.right - rec.left, rec.bottom - rec.top);
  if (w == 0 || h == 0) return null; // camadas de ajuste ou vazias

  Uint8List? read(int id) {
    final data = rec.data[id];
    return data == null || data.length < 2 ? null : _channel(data, w, h);
  }

  final red = read(0);
  if (red == null) return null;
  final green = gray ? red : read(1) ?? red;
  final blue = gray ? red : read(2) ?? red;
  final alpha = read(-1);

  final rgba = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    rgba[i * 4] = red[i];
    rgba[i * 4 + 1] = green[i];
    rgba[i * 4 + 2] = blue[i];
    rgba[i * 4 + 3] = alpha == null ? 255 : alpha[i];
  }

  final maskData = rec.data[-2];
  if (rec.hasMask && maskData != null && maskData.length >= 2) {
    final (mw, mh) = _size(rec.mRight - rec.mLeft, rec.mBottom - rec.mTop);
    final mask = _channel(maskData, mw, mh);
    for (var y = 0; y < h; y++) {
      final my = rec.top + y - rec.mTop;
      for (var x = 0; x < w; x++) {
        final mx = rec.left + x - rec.mLeft;
        final m = (mx >= 0 && my >= 0 && mx < mw && my < mh) ? mask[my * mw + mx] : rec.mDefault;
        final i = (y * w + x) * 4 + 3;
        rgba[i] = rgba[i] * m ~/ 255;
      }
    }
  }

  final name = rec.name.trim().isEmpty ? 'Camada' : rec.name.trim();
  return PsdLayer(name, rec.left, rec.top, w, h, opacity, visible, encodePng(w, h, rgba));
}

/// Um canal: 2 bytes de compressão + dados.
Uint8List _channel(Uint8List data, int w, int h) {
  final out = Uint8List(w * h);
  if (out.isEmpty) return out;
  final compression = (data[0] << 8) | data[1];
  final body = Uint8List.sublistView(data, 2);
  if (compression == 0) {
    out.setRange(0, math.min(out.length, body.length), body);
  } else if (compression == 1) {
    // RLE (PackBits): primeiro vêm os tamanhos de cada linha
    var p = h * 2;
    for (var y = 0; y < h; y++) {
      final end = p + ((body[y * 2] << 8) | body[y * 2 + 1]);
      var o = y * w;
      final rowEnd = o + w;
      while (p < end && o < rowEnd) {
        final n = body[p++];
        if (n < 128) {
          for (var i = 0; i <= n; i++) {
            if (o < rowEnd) out[o++] = body[p];
            p++;
          }
        } else if (n > 128) {
          final v = body[p++];
          for (var i = 0; i < 257 - n && o < rowEnd; i++) {
            out[o++] = v;
          }
        }
      }
      p = end;
    }
  } else if (compression == 2 || compression == 3) {
    final plain = zlib.decode(body);
    out.setRange(0, math.min(out.length, plain.length), plain);
    if (compression == 3) {
      for (var y = 0; y < h; y++) {
        for (var i = y * w + 1; i < (y + 1) * w; i++) {
          out[i] = (out[i] + out[i - 1]) & 0xFF;
        }
      }
    }
  } else {
    throw const FormatException('Compressão de PSD desconhecida.');
  }
  return out;
}

/// PNG RGBA com alfa não pré-multiplicado.
Uint8List encodePng(int w, int h, Uint8List rgba) {
  final stride = w * 4 + 1;
  final raw = Uint8List(stride * h);
  for (var y = 0; y < h; y++) {
    raw.setRange(y * stride + 1, (y + 1) * stride, rgba, y * w * 4);
  }
  List<int> be32(int v) => [(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255];
  final out = BytesBuilder()..add([137, 80, 78, 71, 13, 10, 26, 10]);
  void chunk(String type, List<int> data) {
    final body = [...type.codeUnits, ...data];
    out.add(be32(data.length));
    out.add(body);
    out.add(be32(crc32(body)));
  }

  chunk('IHDR', [...be32(w), ...be32(h), 8, 6, 0, 0, 0]);
  chunk('IDAT', zlib.encode(raw));
  chunk('IEND', const []);
  return out.takeBytes();
}
