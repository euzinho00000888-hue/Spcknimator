import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:xml/xml.dart';

import '../models.dart';
import '../psd.dart' show encodePng;
import '../render.dart';
import '../store.dart';
import '../zip.dart';
import 'shapes.dart';

/// Projeto criado a partir de um .fla e o que não pôde ser convertido.
class FlaResult {
  final Project project;
  final List<String> warnings;
  FlaResult(this.project, this.warnings);
}

/// FLA anterior ao CS5 (formato OLE binário).
bool isOldFla(Uint8List b) =>
    b.length > 4 && b[0] == 0xD0 && b[1] == 0xCF && b[2] == 0x11 && b[3] == 0xE0;

/// Os arquivos do documento XFL, ou null se o ZIP não for um .fla.
Map<String, List<int>>? readXfl(Uint8List bytes) {
  if (bytes.length < 22 || bytes[0] != 0x50 || bytes[1] != 0x4B) return null;
  final raw = {for (final e in unzip(bytes).entries) e.key.replaceAll('\\', '/'): e.value};
  for (final name in raw.keys) {
    if (name == 'DOMDocument.xml' || name.endsWith('/DOMDocument.xml')) {
      final prefix = name.substring(0, name.length - 'DOMDocument.xml'.length);
      return {
        for (final e in raw.entries)
          if (e.key.startsWith(prefix)) e.key.substring(prefix.length): e.value
      };
    }
  }
  return null;
}

XmlElement _xml(List<int> bytes) {
  var text = utf8.decode(bytes, allowMalformed: true);
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  return XmlDocument.parse(text).rootElement;
}

class _Frame {
  final XmlElement xml;
  final int index, duration;
  final List<XmlElement> elements;
  _Frame(this.xml, this.index, this.duration)
      : elements = xml.getElement('elements')?.childElements.toList() ?? [];

  String get tween => xml.getAttribute('tweenType') ?? '';
}

class _Layer {
  final String name, type;
  final bool visible;
  final int? parent;
  final List<_Frame> frames;
  _Layer(this.name, this.type, this.visible, this.parent, this.frames);

  int get end => frames.isEmpty ? 0 : frames.last.index + frames.last.duration;

  /// Posição (na lista) do keyframe que cobre o frame, ou -1.
  int at(int f) {
    for (var i = 0; i < frames.length; i++) {
      if (f >= frames[i].index && f < frames[i].index + frames[i].duration) return i;
    }
    return -1;
  }
}

class _Timeline {
  final String name;
  final List<_Layer> layers; // índice 0 = topo, como no XML
  _Timeline(this.name, this.layers);

  int get length => layers.fold(1, (m, l) => math.max(m, l.end));
}

_Timeline _timeline(XmlElement t) {
  final layers = <_Layer>[];
  for (final l in t.getElement('layers')?.findElements('DOMLayer') ?? const <XmlElement>[]) {
    final frames = [
      for (final f in l.getElement('frames')?.findElements('DOMFrame') ?? const <XmlElement>[])
        _Frame(f, numAttr(f, 'index').toInt(), math.max(1, numAttr(f, 'duration', 1).toInt()))
    ]..sort((a, b) => a.index.compareTo(b.index));
    layers.add(_Layer(
      l.getAttribute('name') ?? 'Camada',
      l.getAttribute('layerType') ?? 'normal',
      l.getAttribute('visible') != 'false',
      int.tryParse(l.getAttribute('parentLayerIndex') ?? ''),
      frames,
    ));
  }
  return _Timeline(t.getAttribute('name') ?? 'Cena', layers);
}

bool _isInstance(XmlElement e) =>
    e.name.local == 'DOMSymbolInstance' || e.name.local == 'DOMBitmapInstance';

/// Uma "peça" de um keyframe: uma instância, ou um bloco de desenhos vizinhos.
List<List<XmlElement>> _units(_Frame f) {
  final out = <List<XmlElement>>[];
  var loose = false;
  for (final e in f.elements) {
    if (_isInstance(e)) {
      out.add([e]);
      loose = false;
    } else if (loose) {
      out.last.add(e);
    } else {
      out.add([e]);
      loose = true;
    }
  }
  return out;
}

/// Matriz separada em posição do pivô, escala, giro e inclinação.
class _State {
  double x, y, sx, sy, rot, skew, alpha;
  _State(this.x, this.y, this.sx, this.sy, this.rot, this.skew, this.alpha);

  factory _State.of(Mat m, math.Point<double> pivot, double alpha) {
    final p = m.apply(pivot.x, pivot.y);
    final sx = math.sqrt(m.a * m.a + m.b * m.b);
    final rot = math.atan2(m.b, m.a);
    final cs = math.cos(rot), sn = math.sin(rot);
    final k = cs * m.c + sn * m.d;
    final sy = -sn * m.c + cs * m.d;
    return _State(p.x, p.y, sx, sy, rot, sy.abs() < 1e-6 ? 0 : k / sy, alpha);
  }

  bool get skewed => skew.abs() > 0.01;

  /// Parte linear (sem translação).
  Mat get linear {
    final cs = math.cos(rot), sn = math.sin(rot), k = skew * sy;
    return Mat(cs * sx, sn * sx, cs * k - sn * sy, sn * k + cs * sy, 0, 0);
  }
}

/// Uma peça num certo frame.
class _Placed {
  final List<XmlElement> unit;
  final String id; // identidade do conteúdo, sem o frame
  final String content; // muda quando o desenho muda
  final _State state;
  final math.Point<double> pivot;
  final Float64List? color;
  final int symbolFrame;
  _Placed(this.unit, this.id, this.content, this.state, this.pivot, this.color, this.symbolFrame);
}

class _Converter {
  final Map<String, _Timeline> symbols = {};
  final Map<String, ui.Image> bitmaps = {};
  final Map<String, math.Point<double>> pivots = {};
  final Map<String, Asset?> cache = {};
  final Map<XmlElement, Leaf?> leaves = {};
  final Set<String> warnings = {};

  Leaf? _leaf(XmlElement e) => leaves.putIfAbsent(e, () {
        if (e.name.local == 'DOMShape') return shapeLeaf(e, bitmaps);
        return textLeaf(e);
      });

  int _symbolFrame(XmlElement e, int offset) {
    final t = symbols[e.getAttribute('libraryItemName')];
    if (t == null) return 0;
    final kind = e.getAttribute('symbolType');
    if (kind == 'button') return 0;
    final len = t.length;
    if (kind != 'graphic') return offset % len; // movie clip: roda em laço
    final first = numAttr(e, 'firstFrame').toInt();
    final loop = e.getAttribute('loop') ?? 'loop';
    if (loop == 'single frame') return math.min(first, len - 1);
    if (loop.startsWith('play once')) return math.min(first + offset, len - 1);
    return (first + offset) % len;
  }

  /// Assinatura do que o símbolo mostra num frame (para reaproveitar imagens).
  String _signature(String name, int f, int depth) {
    final t = symbols[name];
    if (t == null || depth > 12) return name;
    final out = StringBuffer(name);
    for (final l in t.layers) {
      final i = l.at(f);
      out.write('|$i');
      if (i < 0) continue;
      final frame = l.frames[i];
      if (frame.tween == 'motion') out.write('t$f');
      for (final e in frame.elements) {
        _elementSignature(e, f - frame.index, depth, out);
      }
    }
    return out.toString();
  }

  void _elementSignature(XmlElement e, int offset, int depth, StringBuffer out) {
    if (e.name.local == 'DOMSymbolInstance') {
      final name = e.getAttribute('libraryItemName') ?? '';
      out.write('(${_signature(name, _symbolFrame(e, offset), depth + 1)})');
    } else if (e.name.local == 'DOMGroup') {
      for (final m in e.getElement('members')?.childElements ?? const <XmlElement>[]) {
        _elementSignature(m, offset, depth, out);
      }
    }
  }

  math.Point<double> _ownPivot(XmlElement e) {
    final p = e.getElement('transformationPoint')?.getElement('Point');
    return p == null ? const math.Point(0.0, 0.0) : math.Point(numAttr(p, 'x'), numAttr(p, 'y'));
  }

  /// Peças de uma camada num frame, já com a interpolação clássica aplicada.
  List<_Placed> placed(_Layer layer, int f, int depth) {
    final i = layer.at(f);
    if (i < 0) return const [];
    final frame = layer.frames[i];
    final units = _units(frame);
    final next = i + 1 < layer.frames.length ? layer.frames[i + 1] : null;
    final nextUnits =
        frame.tween == 'motion' && next != null ? _units(next) : const <List<XmlElement>>[];
    final offset = f - frame.index;
    final out = <_Placed>[];

    for (var u = 0; u < units.length; u++) {
      final unit = units[u];
      final e = unit.first;
      if (_isInstance(e)) {
        if (e.getAttribute('isVisible') == 'false') continue;
        final name = e.getAttribute('libraryItemName') ?? '';
        final id = '${e.name.local}:$name';
        final pivot = pivots.putIfAbsent('${identityHashCode(layer)}:$u:$id', () => _ownPivot(e));
        final colorXml = e.getElement('color')?.getElement('Color');
        final alpha = colorXml == null ? 1.0 : numAttr(colorXml, 'alphaMultiplier', 1);
        final state = _State.of(xflMatrix(e), pivot, alpha);

        if (u < nextUnits.length && _isInstance(nextUnits[u].first)) {
          final b = nextUnits[u].first;
          final bColor = b.getElement('color')?.getElement('Color');
          final to = _State.of(
              xflMatrix(b), pivot, bColor == null ? 1.0 : numAttr(bColor, 'alphaMultiplier', 1));
          var turn = (to.rot - state.rot) % (2 * math.pi);
          if (turn > math.pi) turn -= 2 * math.pi;
          final dir = frame.xml.getAttribute('motionTweenRotate');
          final times = numAttr(frame.xml, 'motionTweenRotateTimes');
          if (dir == 'clockwise') {
            if (turn < 0) turn += 2 * math.pi;
            turn += 2 * math.pi * times;
          } else if (dir == 'counter-clockwise') {
            if (turn > 0) turn -= 2 * math.pi;
            turn -= 2 * math.pi * times;
          }
          final t = applyEase(_easeOf(frame), offset / frame.duration);
          double mix(double a, double b) => a + (b - a) * t;
          state
            ..x = mix(state.x, to.x)
            ..y = mix(state.y, to.y)
            ..sx = mix(state.sx, to.sx)
            ..sy = mix(state.sy, to.sy)
            ..skew = mix(state.skew, to.skew)
            ..alpha = mix(state.alpha, to.alpha)
            ..rot += turn * t;
        }

        final symbolFrame = e.name.local == 'DOMSymbolInstance' ? _symbolFrame(e, offset) : 0;
        final color = colorValues(colorXml);
        final content = e.name.local == 'DOMSymbolInstance'
            ? '$id:${_signature(name, symbolFrame, depth)}:$color'
            : '$id:$color';
        out.add(_Placed(unit, id, content, state, pivot, color, symbolFrame));
      } else {
        final id = 'draw:${identityHashCode(frame)}:$u';
        final content = StringBuffer(id);
        for (final m in unit) {
          _elementSignature(m, offset, depth, content);
        }
        final pivot = pivots.putIfAbsent(id, () {
          final r = nodeBounds(_nodes(unit, offset, depth), Mat.identity);
          return r == null ? const math.Point(0.0, 0.0) : math.Point(r.center.dx, r.center.dy);
        });
        out.add(_Placed(unit, id, content.toString(), _State.of(Mat.identity, pivot, 1), pivot,
            null, offset));
      }
    }
    return out;
  }

  Ease _easeOf(_Frame f) {
    final a = numAttr(f.xml, 'acceleration');
    if (a < 0) return Ease.easeIn;
    if (a > 0) return Ease.easeOut;
    if (f.xml.getAttribute('hasCustomEase') == 'true') return Ease.easeInOut;
    return Ease.linear;
  }

  /// Nós de elementos soltos (desenhos, grupos, textos e instâncias aninhadas).
  List<Node> _nodes(List<XmlElement> elements, int offset, int depth) {
    final out = <Node>[];
    if (depth > 12) return out;
    for (final e in elements) {
      final kind = e.name.local;
      if (kind == 'DOMShape' || kind.endsWith('Text')) {
        final leaf = _leaf(e);
        if (leaf != null) out.add(leaf);
        if (kind.endsWith('Text')) warnings.add('Textos usam a fonte padrão do aparelho.');
      } else if (kind == 'DOMGroup') {
        final members = e.getElement('members')?.childElements.toList() ?? <XmlElement>[];
        out.addAll(_nodes(members, offset, depth));
      } else if (kind == 'DOMBitmapInstance') {
        final img = bitmaps[e.getAttribute('libraryItemName')];
        if (img != null) out.add(_bitmapLeaf(img, xflMatrix(e)));
      } else if (kind == 'DOMSymbolInstance') {
        if (e.getAttribute('isVisible') == 'false') continue;
        final colorXml = e.getElement('color')?.getElement('Color');
        final color = colorValues(colorXml);
        out.add(Group(
          xflMatrix(e),
          _symbolNodes(
              e.getAttribute('libraryItemName') ?? '', _symbolFrame(e, offset), depth + 1),
          filter: color == null ? null : ui.ColorFilter.matrix(color),
          alpha: colorXml == null ? 1 : numAttr(colorXml, 'alphaMultiplier', 1),
        ));
      } else {
        warnings.add('Elemento não suportado: $kind.');
      }
    }
    return out;
  }

  Leaf _bitmapLeaf(ui.Image img, Mat m) => Leaf(
      m,
      ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      (c) => c.drawImage(
          img, ui.Offset.zero, ui.Paint()..filterQuality = ui.FilterQuality.medium));

  /// Conteúdo de um símbolo num frame, de baixo para cima, com máscaras.
  List<Node> _symbolNodes(String name, int f, int depth) {
    final t = symbols[name];
    if (t == null || depth > 12) return [];

    List<Node> draw(_Layer l) {
      final i = l.at(f);
      if (i < 0) return [];
      final offset = f - l.frames[i].index;
      final out = <Node>[];
      for (final p in placed(l, f, depth)) {
        final e = p.unit.first;
        if (!_isInstance(e)) {
          out.addAll(_nodes(p.unit, offset, depth));
          continue;
        }
        final m = p.state.linear;
        final move = Mat(m.a, m.b, m.c, m.d, p.state.x, p.state.y)
            .translated(-p.pivot.x, -p.pivot.y);
        final List<Node> content;
        if (e.name.local == 'DOMSymbolInstance') {
          content = _symbolNodes(
              e.getAttribute('libraryItemName') ?? '', p.symbolFrame, depth + 1);
        } else {
          final img = bitmaps[e.getAttribute('libraryItemName')];
          content = img == null ? [] : [_bitmapLeaf(img, Mat.identity)];
        }
        final color = p.color;
        out.add(Group(move, content,
            filter: color == null ? null : ui.ColorFilter.matrix(color), alpha: p.state.alpha));
      }
      return out;
    }

    final out = <Node>[];
    for (var i = t.layers.length - 1; i >= 0; i--) {
      final l = t.layers[i];
      if (l.type == 'guide' || l.type == 'folder' || l.type == 'mask') continue;
      final nodes = draw(l);
      final parent = l.parent;
      if (parent != null && parent >= 0 && parent < t.layers.length && t.layers[parent].type == 'mask') {
        out.add(Group(Mat.identity, nodes, mask: draw(t.layers[parent])));
      } else {
        out.addAll(nodes);
      }
    }
    return out;
  }

  /// Desenha a peça numa imagem centrada no pivô. Null se não houver nada.
  Future<Asset?> _asset(Project p, _Placed it, int scale, Mat? skew) async {
    final key = '${it.content}|$scale|${it.pivot}|'
        '${skew == null ? '' : [skew.a, skew.b, skew.c, skew.d].map((v) => v.toStringAsFixed(3)).join(',')}';
    if (cache.containsKey(key)) return cache[key];

    final e = it.unit.first;
    final List<Node> nodes;
    var name = 'desenho';
    if (e.name.local == 'DOMSymbolInstance') {
      name = e.getAttribute('libraryItemName') ?? 'símbolo';
      nodes = _symbolNodes(name, it.symbolFrame, 0);
    } else if (e.name.local == 'DOMBitmapInstance') {
      name = e.getAttribute('libraryItemName') ?? 'imagem';
      final img = bitmaps[name];
      nodes = img == null ? [] : [_bitmapLeaf(img, Mat.identity)];
    } else {
      nodes = _nodes(it.unit, it.symbolFrame, 0);
    }
    final color = it.color;
    final wrapped = color == null
        ? nodes
        : <Node>[Group(Mat.identity, nodes, filter: ui.ColorFilter.matrix(color))];

    var t = Mat(scale.toDouble(), 0, 0, scale.toDouble(), 0, 0);
    if (skew != null) t = t * skew;
    t = t.translated(-it.pivot.x, -it.pivot.y);
    final b = nodeBounds(wrapped, t);
    if (b == null) return cache[key] = null;

    var halfW = math.max(1, math.max(b.left.abs(), b.right.abs()).ceil());
    var halfH = math.max(1, math.max(b.top.abs(), b.bottom.abs()).ceil());
    if (halfW > 2048 || halfH > 2048) warnings.add('Peças maiores que 4096 px foram cortadas.');
    halfW = math.min(halfW, 2048);
    halfH = math.min(halfH, 2048);
    if (cache.length > 2000) {
      throw const FormatException('Animação grande demais (mais de 2000 imagens).');
    }

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.translate(halfW.toDouble(), halfH.toDouble());
    paintNodes(canvas, wrapped, t);
    final picture = rec.endRecording();
    final img = await picture.toImage(halfW * 2, halfH * 2);
    picture.dispose();
    final png = await pngBytes(img);
    img.dispose();
    return cache[key] = await Store.addAsset(p, name.split('/').last, png);
  }

  Future<Pose> _pose(Project p, _Placed it, int scale) async {
    final s = it.state;
    final skew = s.skewed ? s.linear : null;
    final asset = await _asset(p, it, scale, skew);
    return Pose(
      x: s.x,
      y: s.y,
      sx: skew == null ? s.sx / scale : 1 / scale,
      sy: skew == null ? s.sy / scale : 1 / scale,
      rot: skew == null ? s.rot * 180 / math.pi : 0,
      opacity: s.alpha.clamp(0.0, 1.0),
      assetId: asset?.id,
      ease: Ease.hold,
    );
  }

  bool _same(Pose a, Pose b) =>
      a.assetId == b.assetId &&
      (a.x - b.x).abs() < 0.01 &&
      (a.y - b.y).abs() < 0.01 &&
      (a.sx - b.sx).abs() < 0.001 &&
      (a.sy - b.sy).abs() < 0.001 &&
      (a.rot - b.rot).abs() < 0.01 &&
      (a.opacity - b.opacity).abs() < 0.001;

  /// Converte uma camada do palco (uma camada do app para cada peça).
  Future<List<Layer>> layer(Project p, _Layer l, int start, int sceneLength) async {
    final all = <List<_Placed>>[for (var f = 0; f < l.end; f++) placed(l, f, 0)];
    final slots = all.fold(0, (m, list) => math.max(m, list.length));
    final out = <Layer>[];

    for (var s = 0; s < slots; s++) {
      _Placed? item(int f) => f >= 0 && f < all.length && s < all[f].length ? all[f][s] : null;

      var biggest = 1.0;
      for (var f = 0; f < all.length; f++) {
        final it = item(f);
        if (it != null) {
          biggest = math.max(biggest, math.max(it.state.sx.abs(), it.state.sy.abs()));
        }
      }
      final scale = (biggest - 0.05).ceil().clamp(1, 4).toInt();

      final layer = Layer(
          id: newId(), name: slots == 1 ? l.name : '${l.name} ${s + 1}', visible: l.visible);
      Pose? last;
      double? carried; // giro contínuo vindo da interpolação anterior

      void put(int f, Pose pose) {
        layer.keys[start + f] = pose;
        last = pose;
      }

      void clear(int f) {
        if (last?.assetId != null) put(f, Pose(ease: Ease.hold));
      }

      for (var i = 0; i < l.frames.length; i++) {
        final frame = l.frames[i];
        final first = item(frame.index);
        if (first == null) {
          clear(frame.index);
          carried = null;
          continue;
        }

        // interpolação clássica simples vira keyframe editável; o resto é assado
        final end = frame.index + frame.duration;
        final target = item(end);
        var editable = frame.tween == 'motion' &&
            target != null &&
            _isInstance(first.unit.first) &&
            target.id == first.id &&
            target.content == first.content &&
            target.pivot == first.pivot &&
            !first.state.skewed &&
            !target.state.skewed;
        for (var f = frame.index; editable && f < end; f++) {
          editable = item(f)?.content == first.content && !(item(f)?.state.skewed ?? true);
        }

        if (editable) {
          final pose = await _pose(p, first, scale);
          if (carried != null) pose.rot = carried;
          pose.ease = _easeOf(frame);
          put(frame.index, pose);
          var turn = (target!.state.rot - first.state.rot) * 180 / math.pi;
          turn = turn % 360;
          if (turn > 180) turn -= 360;
          final dir = frame.xml.getAttribute('motionTweenRotate');
          final times = numAttr(frame.xml, 'motionTweenRotateTimes');
          if (dir == 'clockwise') {
            if (turn < 0) turn += 360;
            turn += 360 * times;
          } else if (dir == 'counter-clockwise') {
            if (turn > 0) turn -= 360;
            turn -= 360 * times;
          }
          carried = pose.rot + turn;
        } else {
          for (var f = frame.index; f < end; f++) {
            final it = item(f);
            if (it == null) {
              clear(f);
              continue;
            }
            final pose = await _pose(p, it, scale);
            final forced = f == frame.index && carried != null && !it.state.skewed;
            if (forced) pose.rot = carried!;
            final previous = last;
            if (forced || previous == null || !_same(previous, pose)) put(f, pose);
          }
          carried = null;
        }
      }
      if (l.end < sceneLength) clear(l.end);
      // a camada não pode continuar na cena seguinte
      clear(sceneLength);
      if (layer.keys.values.any((k) => k.assetId != null)) out.add(layer);
    }
    return out;
  }
}

/// Imagem guardada em bin/*.dat (formato sem perdas do Animate, ou JPEG/PNG).
Future<ui.Image> _decodeBitmap(List<int> raw) async {
  final b = Uint8List.fromList(raw);
  if (b.length < 26 || b[0] != 0x03 || b[1] != 0x05) return Store.decode(b);
  final d = ByteData.sublistView(b);
  final w = d.getUint16(4, Endian.little), h = d.getUint16(6, Endian.little);
  Uint8List pixels;
  if (b[25] == 1) {
    final packed = BytesBuilder();
    var p = 26;
    while (p + 2 <= b.length) {
      final n = d.getUint16(p, Endian.little);
      p += 2;
      if (n == 0 || p + n > b.length) break;
      packed.add(Uint8List.sublistView(b, p, p + n));
      p += n;
    }
    pixels = Uint8List.fromList(zlib.decode(packed.takeBytes()));
  } else {
    pixels = Uint8List.sublistView(b, 26);
  }
  if (w < 1 || h < 1 || w > 8192 || h > 8192 || pixels.length < w * h * 4) {
    throw const FormatException('bitmap não reconhecido');
  }
  final rgba = Uint8List(w * h * 4);
  for (var i = 0; i < w * h * 4; i += 4) {
    final a = pixels[i];
    for (var c = 0; c < 3; c++) {
      rgba[i + c] = a == 0 ? 0 : math.min(255, pixels[i + 1 + c] * 255 ~/ a);
    }
    rgba[i + 3] = a;
  }
  return Store.decode(encodePng(w, h, rgba));
}

/// Cria um projeto (modo Keyframes) a partir dos arquivos de um .fla.
Future<FlaResult> importFla(Map<String, List<int>> files, String fileName) async {
  final root = _xml(files['DOMDocument.xml']!);
  final converter = _Converter();
  final project = Project(
    id: newId(),
    name: fileName.replaceAll(RegExp(r'\.[^.]+$'), ''),
    mode: ProjectMode.keyframe,
    width: numAttr(root, 'width', 550).round(),
    height: numAttr(root, 'height', 400).round(),
    fps: math.max(1, numAttr(root, 'frameRate', 24).round()),
    bg: xflColor(root.getAttribute('backgroundColor') ?? '#FFFFFF', 1).value,
  );

  try {
    for (final e in files.entries) {
      if (!e.key.startsWith('LIBRARY/') || !e.key.toLowerCase().endsWith('.xml')) continue;
      final item = _xml(e.value);
      final name = item.getAttribute('name');
      final t = item.getElement('timeline')?.getElement('DOMTimeline');
      if (name != null && t != null) converter.symbols[name] = _timeline(t);
    }

    for (final item
        in root.getElement('media')?.findElements('DOMBitmapItem') ?? const <XmlElement>[]) {
      final name = item.getAttribute('name');
      if (name == null) continue;
      final data = files['LIBRARY/${item.getAttribute('href') ?? name}'] ??
          files['bin/${item.getAttribute('bitmapDataHRef')}'];
      try {
        if (data == null) throw const FormatException('sem dados');
        converter.bitmaps[name] = await _decodeBitmap(data);
      } catch (_) {
        converter.warnings.add('Não foi possível ler a imagem "$name".');
      }
    }

    final scenes = [
      for (final t
          in root.getElement('timelines')?.findElements('DOMTimeline') ?? const <XmlElement>[])
        _timeline(t)
    ];
    final total = scenes.fold(0, (n, s) => n + s.length);
    if (total < 1) throw const FormatException('O .fla não tem linha do tempo.');
    if (total > 5000) throw const FormatException('Animação com mais de 5000 frames.');
    project.length = total;

    var start = 0;
    for (final scene in scenes) {
      if (scenes.length > 1) project.labels[start] = scene.name;
      for (var i = scene.layers.length - 1; i >= 0; i--) {
        final l = scene.layers[i];
        for (final f in l.frames) {
          final label = f.xml.getAttribute('name');
          if (label != null) project.labels[start + f.index] = label;
          if (f.tween == 'motion object') {
            converter.warnings.add('Motion Tween novo ficou parado. No Animate, use '
                '"Convert to Frame by Frame Animation" antes de importar.');
          }
          if (f.tween == 'shape') {
            converter.warnings.add('Shape Tween: só os keyframes foram importados.');
          }
          if (f.xml.getAttribute('soundName') != null) {
            converter.warnings.add('Sons não são importados.');
          }
        }
        if (l.type == 'mask') {
          converter.warnings.add('Máscaras do palco não são aplicadas (só dentro de símbolos).');
          continue;
        }
        if (l.type == 'guide' || l.type == 'folder') continue;
        if (l.type == 'camera') {
          converter.warnings.add('A câmera não é importada.');
          continue;
        }
        project.layers.addAll(await converter.layer(project, l, start, scene.length));
      }
      start += scene.length;
    }
    // chaves depois do último frame não servem para nada
    for (final l in project.layers) {
      l.keys.removeWhere((f, _) => f >= total);
    }
    if (project.layers.isEmpty) {
      throw const FormatException('Nada visível para importar neste .fla.');
    }
    await Store.save(project);
    return FlaResult(project, converter.warnings.toList());
  } catch (_) {
    await Store.delete(project);
    rethrow;
  } finally {
    for (final img in converter.bitmaps.values) {
      img.dispose();
    }
  }
}
