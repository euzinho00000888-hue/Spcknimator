import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:xml/xml.dart';

import '../models.dart';
import '../render.dart';

/// Atributo numérico de um elemento XML.
double numAttr(XmlElement e, String name, [double def = 0]) =>
    double.tryParse(e.getAttribute(name) ?? '') ?? def;

/// `<matrix><Matrix a b c d tx ty/></matrix>` dentro de [e]; identidade se faltar.
Mat xflMatrix(XmlElement e) {
  final m = e.getElement('matrix')?.getElement('Matrix');
  if (m == null) return Mat.identity;
  return Mat(numAttr(m, 'a', 1), numAttr(m, 'b'), numAttr(m, 'c'), numAttr(m, 'd', 1),
      numAttr(m, 'tx'), numAttr(m, 'ty'));
}

ui.Color xflColor(String? hex, double alpha) {
  var rgb = 0;
  if (hex != null && hex.startsWith('#')) rgb = int.tryParse(hex.substring(1), radix: 16) ?? 0;
  final a = (alpha.clamp(0.0, 1.0) * 255).round();
  return ui.Color((a << 24) | rgb);
}

/// Algo desenhável, com a matriz que leva ao espaço do pai.
abstract class Node {}

class Leaf extends Node {
  final Mat mat;
  final ui.Rect bounds;
  final void Function(ui.Canvas) paint;
  Leaf(this.mat, this.bounds, this.paint);
}

class Group extends Node {
  final Mat mat;
  final List<Node> children;
  final List<Node>? mask;
  final ui.ColorFilter? filter;
  final double alpha;
  Group(this.mat, this.children, {this.mask, this.filter, this.alpha = 1});
}

ui.Rect? nodeBounds(List<Node> nodes, Mat parent) {
  ui.Rect? out;
  for (final n in nodes) {
    ui.Rect? r;
    if (n is Leaf) {
      final m = parent * n.mat;
      final b = n.bounds;
      final pts = [
        m.apply(b.left, b.top),
        m.apply(b.right, b.top),
        m.apply(b.left, b.bottom),
        m.apply(b.right, b.bottom),
      ];
      r = ui.Rect.fromLTRB(
        pts.map((p) => p.x).reduce(math.min),
        pts.map((p) => p.y).reduce(math.min),
        pts.map((p) => p.x).reduce(math.max),
        pts.map((p) => p.y).reduce(math.max),
      );
    } else if (n is Group) {
      r = nodeBounds(n.children, parent * n.mat);
    }
    if (r != null) out = out == null ? r : out.expandToInclude(r);
  }
  return out;
}

void paintNodes(ui.Canvas canvas, List<Node> nodes, Mat parent) {
  for (final n in nodes) {
    if (n is Leaf) {
      canvas.save();
      canvas.transform(matrix4(parent * n.mat));
      n.paint(canvas);
      canvas.restore();
    } else if (n is Group) {
      final m = parent * n.mat;
      final layered = n.mask != null || n.filter != null || n.alpha < 1;
      if (layered) {
        final paint = ui.Paint()..color = ui.Color.fromRGBO(255, 255, 255, n.alpha.clamp(0.0, 1.0));
        if (n.filter != null) paint.colorFilter = n.filter;
        canvas.saveLayer(null, paint);
      }
      paintNodes(canvas, n.children, m);
      if (n.mask != null) {
        canvas.saveLayer(null, ui.Paint()..blendMode = ui.BlendMode.dstIn);
        paintNodes(canvas, n.mask!, m);
        canvas.restore();
      }
      if (layered) canvas.restore();
    }
  }
}

/// Trecho de borda, em twips. Com controle = curva quadrática.
class _Seg {
  final double x0, y0, x1, y1;
  final double? cx, cy;
  _Seg(this.x0, this.y0, this.x1, this.y1, [this.cx, this.cy]);
  _Seg reversed() => _Seg(x1, y1, x0, y0, cx, cy);
  (int, int) get start => ((x0 * 256).round(), (y0 * 256).round());
  (int, int) get end => ((x1 * 256).round(), (y1 * 256).round());
  void addTo(ui.Path path) {
    if (cx == null) {
      path.lineTo(x1 / 20, y1 / 20);
    } else {
      path.quadraticBezierTo(cx! / 20, cy! / 20, x1 / 20, y1 / 20);
    }
  }
}

final _token = RegExp(r'[!|/\[\]S]|#[0-9A-Fa-f]+(?:\.[0-9A-Fa-f]+)?|-?\d+(?:\.\d+)?');

/// Número do formato XFL: decimal, ou hexadecimal 24.8 com sinal ("#FFFF9C.80").
double _number(String s) {
  if (!s.startsWith('#')) return double.parse(s);
  final parts = s.substring(1).split('.');
  final whole = int.parse(parts[0], radix: 16);
  final frac = parts.length > 1 ? int.parse(parts[1].padRight(2, '0').substring(0, 2), radix: 16) : 0;
  var v = (whole << 8) | frac;
  if (v >= 0x80000000) v -= 0x100000000;
  return v / 256;
}

List<_Seg> _parseEdges(String data) {
  final t = [for (final m in _token.allMatches(data)) m[0]!];
  final out = <_Seg>[];
  var i = 0;
  var x = 0.0, y = 0.0;
  double next() => _number(t[i++]);
  while (i < t.length) {
    final cmd = t[i++];
    if (cmd == '!' && i + 2 <= t.length) {
      x = next();
      y = next();
    } else if ((cmd == '|' || cmd == '/') && i + 2 <= t.length) {
      final nx = next(), ny = next();
      out.add(_Seg(x, y, nx, ny));
      x = nx;
      y = ny;
    } else if ((cmd == '[' || cmd == ']') && i + 4 <= t.length) {
      final cx = next(), cy = next(), nx = next(), ny = next();
      out.add(_Seg(x, y, nx, ny, cx, cy));
      x = nx;
      y = ny;
    } else if (cmd == 'S') {
      i++; // marca de seleção do editor
    }
  }
  return out;
}

/// Junta os trechos soltos de um preenchimento em contornos fechados.
ui.Path _fillPath(List<_Seg> segs) {
  final byStart = <(int, int), List<int>>{};
  for (var i = 0; i < segs.length; i++) {
    byStart.putIfAbsent(segs[i].start, () => []).add(i);
  }
  final used = List<bool>.filled(segs.length, false);
  final path = ui.Path()..fillType = ui.PathFillType.evenOdd;
  for (var i = 0; i < segs.length; i++) {
    if (used[i]) continue;
    final first = segs[i].start;
    path.moveTo(segs[i].x0 / 20, segs[i].y0 / 20);
    var j = i;
    while (true) {
      used[j] = true;
      segs[j].addTo(path);
      final end = segs[j].end;
      if (end == first) break;
      final options = byStart[end];
      if (options == null) break;
      while (options.isNotEmpty && used[options.last]) {
        options.removeLast();
      }
      if (options.isEmpty) break;
      j = options.removeLast();
    }
    path.close();
  }
  return path;
}

/// Tinta de um FillStyle (cor, degradê ou bitmap).
ui.Paint _fillPaint(XmlElement style, Map<String, ui.Image> bitmaps) {
  final paint = ui.Paint()..isAntiAlias = true;
  for (final c in style.childElements) {
    final kind = c.name.local;
    if (kind == 'SolidColor') {
      paint.color = xflColor(c.getAttribute('color'), numAttr(c, 'alpha', 1));
    } else if (kind == 'LinearGradient' || kind == 'RadialGradient') {
      final colors = <ui.Color>[];
      final stops = <double>[];
      for (final g in c.findElements('GradientEntry')) {
        colors.add(xflColor(g.getAttribute('color'), numAttr(g, 'alpha', 1)));
        stops.add(numAttr(g, 'ratio').clamp(0.0, 1.0));
      }
      if (colors.isEmpty) continue;
      if (colors.length == 1) {
        paint.color = colors.first;
        continue;
      }
      final m = matrix4(xflMatrix(c));
      final spread = c.getAttribute('spreadMethod');
      final tile = spread == 'reflect'
          ? ui.TileMode.mirror
          : spread == 'repeat'
              ? ui.TileMode.repeated
              : ui.TileMode.clamp;
      paint.color = const ui.Color(0xFF000000);
      paint.shader = kind == 'LinearGradient'
          ? ui.Gradient.linear(
              const ui.Offset(-819.2, 0), const ui.Offset(819.2, 0), colors, stops, tile, m)
          : ui.Gradient.radial(ui.Offset.zero, 819.2, colors, stops, tile, m);
    } else if (kind == 'BitmapFill' || kind == 'ClippedBitmapFill') {
      final img = bitmaps[c.getAttribute('bitmapPath')];
      if (img == null) continue;
      final m = xflMatrix(c);
      paint.color = const ui.Color(0xFF000000);
      paint.shader = ui.ImageShader(img, ui.TileMode.clamp, ui.TileMode.clamp,
          matrix4(Mat(m.a / 20, m.b / 20, m.c / 20, m.d / 20, m.tx, m.ty)));
    }
  }
  return paint;
}

/// Converte um DOMShape num nó desenhável (null se não tiver nada visível).
Leaf? shapeLeaf(XmlElement shape, Map<String, ui.Image> bitmaps) {
  final fills = <int, List<_Seg>>{};
  final strokes = <int, List<_Seg>>{};
  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;
  void see(double x, double y) {
    minX = math.min(minX, x / 20);
    minY = math.min(minY, y / 20);
    maxX = math.max(maxX, x / 20);
    maxY = math.max(maxY, y / 20);
  }

  for (final edge in shape.getElement('edges')?.findElements('Edge') ?? const <XmlElement>[]) {
    final data = edge.getAttribute('edges');
    if (data == null) continue;
    final segs = _parseEdges(data);
    final f0 = int.tryParse(edge.getAttribute('fillStyle0') ?? '') ?? 0;
    final f1 = int.tryParse(edge.getAttribute('fillStyle1') ?? '') ?? 0;
    final st = int.tryParse(edge.getAttribute('strokeStyle') ?? '') ?? 0;
    for (final s in segs) {
      see(s.x0, s.y0);
      see(s.x1, s.y1);
      if (s.cx != null) see(s.cx!, s.cy!);
      if (f0 != f1) {
        if (f1 > 0) fills.putIfAbsent(f1, () => []).add(s);
        if (f0 > 0) fills.putIfAbsent(f0, () => []).add(s.reversed());
      }
      if (st > 0) strokes.putIfAbsent(st, () => []).add(s);
    }
  }
  if (minX > maxX) return null;

  final draws = <(ui.Path, ui.Paint)>[];
  for (final style in shape.getElement('fills')?.findElements('FillStyle') ?? const <XmlElement>[]) {
    final segs = fills[int.tryParse(style.getAttribute('index') ?? '') ?? 0];
    if (segs != null) draws.add((_fillPath(segs), _fillPaint(style, bitmaps)));
  }

  var pad = 1.0;
  for (final style
      in shape.getElement('strokes')?.findElements('StrokeStyle') ?? const <XmlElement>[]) {
    final segs = strokes[int.tryParse(style.getAttribute('index') ?? '') ?? 0];
    if (segs == null || style.childElements.isEmpty) continue;
    final s = style.childElements.first;
    final fill = s.getElement('fill');
    final paint = fill == null ? (ui.Paint()..color = const ui.Color(0xFF000000)) : _fillPaint(fill, bitmaps);
    final weight = math.max(0.5, numAttr(s, 'weight', 1));
    final caps = s.getAttribute('caps');
    final joints = s.getAttribute('joints');
    paint
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = weight
      ..strokeCap = caps == 'none'
          ? ui.StrokeCap.butt
          : caps == 'square'
              ? ui.StrokeCap.square
              : ui.StrokeCap.round
      ..strokeJoin = joints == 'miter'
          ? ui.StrokeJoin.miter
          : joints == 'bevel'
              ? ui.StrokeJoin.bevel
              : ui.StrokeJoin.round;
    final path = ui.Path();
    (int, int)? at;
    for (final seg in segs) {
      if (at != seg.start) path.moveTo(seg.x0 / 20, seg.y0 / 20);
      seg.addTo(path);
      at = seg.end;
    }
    pad = math.max(pad, weight);
    draws.add((path, paint));
  }
  if (draws.isEmpty) return null;

  return Leaf(xflMatrix(shape), ui.Rect.fromLTRB(minX - pad, minY - pad, maxX + pad, maxY + pad), (c) {
    for (final (path, paint) in draws) {
      c.drawPath(path, paint);
    }
  });
}

/// Texto, desenhado com a fonte padrão do aparelho.
Leaf? textLeaf(XmlElement e) {
  final runs = e.getElement('textRuns')?.findElements('DOMTextRun').toList() ?? [];
  if (runs.isEmpty) return null;
  final align = runs.first.getElement('textAttrs')?.getElement('DOMTextAttrs')?.getAttribute('alignment');
  final builder = ui.ParagraphBuilder(ui.ParagraphStyle(
      textAlign: align == 'center'
          ? ui.TextAlign.center
          : align == 'right'
              ? ui.TextAlign.right
              : ui.TextAlign.left));
  for (final run in runs) {
    final a = run.getElement('textAttrs')?.getElement('DOMTextAttrs');
    builder.pushStyle(ui.TextStyle(
      color: xflColor(a?.getAttribute('fillColor'), a == null ? 1 : numAttr(a, 'alpha', 1)),
      fontSize: a == null ? 12 : numAttr(a, 'size', 12),
    ));
    builder.addText((run.getElement('characters')?.innerText ?? '').replaceAll('\r', '\n'));
    builder.pop();
  }
  final width = math.max(1.0, numAttr(e, 'width', 200));
  final paragraph = builder.build()..layout(ui.ParagraphConstraints(width: width + 4));
  final left = numAttr(e, 'left');
  return Leaf(xflMatrix(e), ui.Rect.fromLTWH(left, 0, width + 4, paragraph.height),
      (c) => c.drawParagraph(paragraph, ui.Offset(left, 0)));
}

/// Matriz de cor (brilho, tom ou avançado). O alfa fica por conta da opacidade.
Float64List? colorValues(XmlElement? c) {
  if (c == null) return null;
  var r = numAttr(c, 'redMultiplier', 1),
      g = numAttr(c, 'greenMultiplier', 1),
      b = numAttr(c, 'blueMultiplier', 1);
  var ro = numAttr(c, 'redOffset'), go = numAttr(c, 'greenOffset'), bo = numAttr(c, 'blueOffset');
  final bright = numAttr(c, 'brightness');
  if (bright != 0) {
    r = g = b = 1 - bright.abs();
    ro = go = bo = bright > 0 ? 255 * bright : 0;
  }
  final tint = c.getAttribute('tintColor');
  if (tint != null) {
    final t = numAttr(c, 'tintMultiplier', 1);
    final color = xflColor(tint, 1).value;
    r = g = b = 1 - t;
    ro = ((color >> 16) & 255) * t;
    go = ((color >> 8) & 255) * t;
    bo = (color & 255) * t;
  }
  if (r == 1 && g == 1 && b == 1 && ro == 0 && go == 0 && bo == 0) return null;
  return Float64List.fromList([
    r, 0, 0, 0, ro, //
    0, g, 0, 0, go, //
    0, 0, b, 0, bo, //
    0, 0, 0, 1, 0,
  ]);
}
