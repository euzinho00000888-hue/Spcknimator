import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

final List<int> _crcTable = List.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// ZIP sem compressão (os PNGs já são comprimidos).
Uint8List zipStore(Map<String, List<int>> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  List<int> le16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
  List<int> le32(int v) => [...le16(v & 0xFFFF), ...le16((v >> 16) & 0xFFFF)];

  files.forEach((name, data) {
    final n = utf8.encode(name);
    final crc = crc32(data);
    final offset = out.length;
    final common = [
      ...le16(20), ...le16(0x0800), ...le16(0), ...le16(0), ...le16(0x21), //
      ...le32(crc), ...le32(data.length), ...le32(data.length), ...le16(n.length), ...le16(0),
    ];
    out.add([...le32(0x04034b50), ...common]);
    out.add(n);
    out.add(data);
    central.add([
      ...le32(0x02014b50), ...le16(20), ...common, //
      ...le16(0), ...le16(0), ...le16(0), ...le32(0), ...le32(offset),
    ]);
    central.add(n);
  });

  final cdOffset = out.length;
  final cd = central.takeBytes();
  out.add(cd);
  out.add([
    ...le32(0x06054b50), ...le16(0), ...le16(0), ...le16(files.length), ...le16(files.length), //
    ...le32(cd.length), ...le32(cdOffset), ...le16(0),
  ]);
  return out.takeBytes();
}

/// Lê ZIPs com entradas "store" ou "deflate".
Map<String, List<int>> unzip(List<int> raw) {
  final bytes = Uint8List.fromList(raw);
  final b = ByteData.sublistView(bytes);
  var end = bytes.length - 22;
  while (end >= 0 && b.getUint32(end, Endian.little) != 0x06054b50) {
    end--;
  }
  if (end < 0) throw const FormatException('ZIP inválido');
  final count = b.getUint16(end + 10, Endian.little);
  var p = b.getUint32(end + 16, Endian.little);
  final out = <String, List<int>>{};
  for (var i = 0; i < count; i++) {
    final method = b.getUint16(p + 10, Endian.little);
    final size = b.getUint32(p + 20, Endian.little);
    final nameLen = b.getUint16(p + 28, Endian.little);
    final extra = b.getUint16(p + 30, Endian.little);
    final comment = b.getUint16(p + 32, Endian.little);
    final local = b.getUint32(p + 42, Endian.little);
    final name = utf8.decode(bytes.sublist(p + 46, p + 46 + nameLen), allowMalformed: true);
    final start = local +
        30 +
        b.getUint16(local + 26, Endian.little) +
        b.getUint16(local + 28, Endian.little);
    final data = bytes.sublist(start, start + size);
    if (method == 0) {
      out[name] = data;
    } else if (method == 8) {
      out[name] = ZLibDecoder(raw: true).convert(data);
    }
    p += 46 + nameLen + extra + comment;
  }
  return out;
}
