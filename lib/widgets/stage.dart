import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../controller.dart';
import '../models.dart';
import '../render.dart';
import '../settings.dart';

class Stage extends StatefulWidget {
  final EditorController c;
  const Stage(this.c, {super.key});

  @override
  State<Stage> createState() => _StageState();
}

class _StageState extends State<Stage> {
  double _zoom = 1;
  Offset _pan = Offset.zero;

  // estado do gesto
  Pose? _start;
  Offset _origin = Offset.zero;
  double _startZoom = 1;
  Offset _startPan = Offset.zero;
  Offset _worldPivot = Offset.zero;
  Mat _parent = Mat.identity;
  bool _checkpointed = false;
  int _fingers = 0;

  // Modern
  Offset _anchor = Offset.zero; // ponto do palco sob os dedos ao começar a navegar
  final Map<int, Offset> _ptrs = {};
  bool _eraseArmed = false; // dedo no chão, ainda sem apagar
  bool _eraseActive = false;
  Offset _eraseDown = Offset.zero;

  EditorController get c => widget.c;

  double _fit(Size s) =>
      math.min(s.width / c.project.width, s.height / c.project.height) * 0.92;

  Offset _topLeft(Size s) {
    final k = _fit(s) * _zoom;
    return Offset((s.width - c.project.width * k) / 2, (s.height - c.project.height * k) / 2) +
        _pan;
  }

  Offset _toStage(Offset screen, Size s) => (screen - _topLeft(s)) / (_fit(s) * _zoom);

  void _tap(Offset pos, Size size) {
    if (c.legacy) return _tapLegacy(pos, size);
    if (c.playing || c.tool == Tool.view || c.tool == Tool.eraser) return;
    if (c.tool == Tool.pivot && c.layer != null) return _tapPivot(pos, size);
    final q = _toStage(pos, size);
    for (final item in c.project.itemsAt(c.frame.toDouble()).reversed) {
      if (item.layer.locked) continue;
      final local = item.matrix.invert(q.dx, q.dy);
      if (local != null &&
          local.x >= 0 &&
          local.y >= 0 &&
          local.x <= item.asset.width &&
          local.y <= item.asset.height) {
        c.select(item.layer.id);
        return;
      }
    }
    // tocou no vazio: tira a seleção
    c.select(null);
  }

  void _tapPivot(Offset pos, Size size) {
    final l = c.layer;
    if (l == null || l.locked || c.pose == null) {
      c.say?.call('A camada não tem desenho neste frame.');
      return;
    }
    c.checkpoint();
    if (_setPivotAt(pos, size)) c.changed();
  }

  /// Põe o pivô da camada selecionada sob o ponto da tela.
  bool _setPivotAt(Offset pos, Size size) {
    final l = c.layer;
    if (l == null || l.locked) return false;
    final q = _toStage(pos, size);
    for (final item in c.project.itemsAt(c.frame.toDouble())) {
      if (item.layer.id != l.id) continue;
      final local = item.matrix.invert(q.dx, q.dy);
      if (local == null) return false;
      c.setPivot(l, local.x / item.asset.width, local.y / item.asset.height);
      return true;
    }
    return false;
  }

  void _tapLegacy(Offset pos, Size size) {
    if (c.playing || c.tool == Tool.view) return;
    final q = _toStage(pos, size);
    for (final item in c.project.itemsAt(c.frame.toDouble()).reversed) {
      if (item.layer.locked) continue;
      final local = item.matrix.invert(q.dx, q.dy);
      if (local != null &&
          local.x >= 0 &&
          local.y >= 0 &&
          local.x <= item.asset.width &&
          local.y <= item.asset.height) {
        c.select(item.layer.id);
        return;
      }
    }
  }

  void _begin(Offset focal, Size size, int fingers) {
    _fingers = fingers;
    _origin = focal;
    _startZoom = _zoom;
    _startPan = _pan;
    _anchor = _toStage(focal, size);
    _start = c.pose?.copy();
    final l = c.layer;
    if (l != null) {
      _parent = c.project.parentMatrix(l, c.frame.toDouble());
      final p = _start;
      if (p != null) {
        final w = _parent.apply(p.x, p.y);
        _worldPivot = Offset(w.x, w.y);
      }
    }
  }

  /// Modern: dois dedos sempre navegam (zoom e mover a tela). Um dedo usa a
  /// ferramenta ativa; sem camada selecionada, ele move a tela.
  void _updateModern(ScaleUpdateDetails d, Size size) {
    if (c.playing) return;
    if (d.pointerCount != _fingers) {
      _begin(d.localFocalPoint, size, d.pointerCount);
      return;
    }
    final l = c.layer;
    final tool = c.tool;
    // a borracha é tratada pelo Listener (pega o toque simples e o traço)
    if (tool == Tool.eraser && d.pointerCount == 1) return;

    final navigate = d.pointerCount >= 2 ||
        tool == Tool.view ||
        tool == Tool.select ||
        l == null ||
        l.locked;
    if (navigate) {
      setState(() {
        _zoom = (_startZoom * d.scale).clamp(0.2, 12.0);
        final k = _fit(size) * _zoom;
        final base = Offset(
            (size.width - c.project.width * k) / 2, (size.height - c.project.height * k) / 2);
        _pan = d.localFocalPoint - _anchor * k - base;
      });
      return;
    }

    final start = _start;
    if (start == null) return;
    if (!_checkpointed) {
      if ((d.localFocalPoint - _origin).distance < 3) return;
      c.checkpoint();
      _checkpointed = true;
    }

    if (tool == Tool.pivot) {
      _setPivotAt(d.localFocalPoint, size);
      c.changed();
      return;
    }

    final key = c.keyForEdit()!;
    final k = _fit(size) * _zoom;
    final delta = (d.localFocalPoint - _origin) / k;
    if (tool == Tool.move) {
      final v = _parent.invertVector(delta.dx, delta.dy);
      key.x = start.x + v.x;
      key.y = start.y + v.y;
      if (c.snap) {
        key.x = (key.x / 10).round() * 10.0;
        key.y = (key.y / 10).round() * 10.0;
      }
    } else {
      final a = _toStage(_origin, size) - _worldPivot;
      final b = _toStage(d.localFocalPoint, size) - _worldPivot;
      if (tool == Tool.rotate) {
        var turn = (b.direction - a.direction) * 180 / math.pi;
        if (turn > 180) turn -= 360;
        if (turn < -180) turn += 360;
        key.rot = start.rot + turn;
        if (c.snap) key.rot = (key.rot / 15).round() * 15.0;
      } else if (a.distance > 1) {
        final f = b.distance / a.distance;
        key.sx = start.sx * f;
        key.sy = start.sy * f;
      }
    }
    c.changed();
  }

  // ---------- Modern: dedos no palco (cursor, borracha) ----------

  void _ptrDown(PointerDownEvent e, Size size) {
    _ptrs[e.pointer] = e.localPosition;
    if (c.legacy || c.playing) return;
    if (_ptrs.length == 1) {
      c.setCursor(_toStage(e.localPosition, size));
      if (c.tool == Tool.eraser) {
        _eraseArmed = true;
        _eraseActive = false;
        _eraseDown = e.localPosition;
      }
    } else {
      // segundo dedo: era navegação, não traço
      _eraseArmed = false;
      if (_eraseActive) {
        _eraseActive = false;
        c.eraseEnd();
      }
      c.cursor = null;
    }
  }

  void _ptrMove(PointerMoveEvent e, Size size) {
    _ptrs[e.pointer] = e.localPosition;
    if (c.legacy || c.playing || _ptrs.length != 1) return;
    final st = _toStage(e.localPosition, size);
    if (_eraseArmed && !_eraseActive) {
      if ((e.localPosition - _eraseDown).distance < 4) return;
      _eraseArmed = false;
      _eraseActive = c.eraseBegin(_toStage(_eraseDown, size));
    }
    if (_eraseActive) {
      c.eraseMove(st);
      c.cursor = st;
    } else {
      c.setCursor(st);
    }
  }

  void _ptrUp(PointerEvent e, Size size, {required bool cancelled}) {
    _ptrs.remove(e.pointer);
    if (c.legacy) return;
    if (_eraseArmed && _ptrs.isEmpty && !cancelled && !c.playing) {
      // toque simples com a borracha: apaga um ponto
      _eraseArmed = false;
      if (c.eraseBegin(_toStage(_eraseDown, size))) c.eraseEnd();
    }
    _eraseArmed = false;
    if (_eraseActive) {
      _eraseActive = false;
      c.eraseEnd();
    }
    if (_ptrs.isEmpty && c.cursor != null) c.setCursor(null);
  }

  // ---------- Modern: textos sobre o palco ----------

  static const _hints = {
    Tool.move: 'Mover: arraste para mover a camada selecionada',
    Tool.scale: 'Escala: arraste para aumentar ou diminuir',
    Tool.rotate: 'Girar: arraste em volta do ponto amarelo (pivô)',
    Tool.pivot: 'Pivô: toque ou arraste para pôr o ponto de giro',
    Tool.view: 'Mão: arraste para mover a tela',
    Tool.select: 'Selecionar: toque num desenho (toque no vazio para soltar)',
    Tool.eraser: 'Borracha: arraste sobre o desenho (ajuste abaixo)',
  };

  String _hint() {
    final tool = c.tool;
    final needsLayer = tool == Tool.move ||
        tool == Tool.scale ||
        tool == Tool.rotate ||
        tool == Tool.pivot ||
        tool == Tool.eraser;
    if (needsLayer && c.layer == null) {
      return 'Nenhuma camada selecionada. Toque num desenho ou escolha em Camadas.';
    }
    return '${_hints[tool]!}  •  2 dedos: zoom e mover a tela';
  }

  String _coords() {
    final l = c.layer;
    final pose = c.pose;
    final finger = c.cursor;
    final parts = <String>[];
    if (l != null && pose != null) {
      for (final item in c.project.itemsAt(c.frame.toDouble())) {
        if (item.layer.id != l.id) continue;
        final pv = item.matrix.apply(
            l.px * item.asset.width, l.py * item.asset.height);
        parts.add('${l.name}: X ${pv.x.round()}  Y ${pv.y.round()}  '
            '${pose.rot.toStringAsFixed(0)}°  ${pose.sx.toStringAsFixed(2)}x');
      }
    } else if (l != null) {
      parts.add('${l.name}: sem desenho neste frame');
    }
    if (finger != null) {
      parts.add('Dedo: ${finger.dx.round()}, ${finger.dy.round()}');
    }
    return parts.isEmpty ? 'Palco ${c.project.width}x${c.project.height}' : parts.join('\n');
  }

  void _updateLegacy(ScaleUpdateDetails d, Size size) {
    if (c.playing) return;
    // ao mudar o número de dedos, recomeça o gesto para não dar salto
    if (d.pointerCount != _fingers) {
      _begin(d.localFocalPoint, size, d.pointerCount);
      return;
    }
    if (c.tool == Tool.view) {
      setState(() {
        _zoom = (_startZoom * d.scale).clamp(0.2, 12.0);
        _pan = _startPan + (d.localFocalPoint - _origin);
      });
      return;
    }
    final start = _start;
    final l = c.layer;
    if (start == null || l == null || l.locked) return;
    if (!_checkpointed) {
      if ((d.localFocalPoint - _origin).distance < 3 && d.pointerCount == 1) return;
      c.checkpoint();
      _checkpointed = true;
    }
    final key = c.keyForEdit()!;
    final k = _fit(size) * _zoom;
    final delta = (d.localFocalPoint - _origin) / k;

    void move() {
      final v = _parent.invertVector(delta.dx, delta.dy);
      key.x = start.x + v.x;
      key.y = start.y + v.y;
      if (c.snap) {
        key.x = (key.x / 10).round() * 10.0;
        key.y = (key.y / 10).round() * 10.0;
      }
    }

    if (d.pointerCount >= 2) {
      move();
      key.sx = start.sx * d.scale;
      key.sy = start.sy * d.scale;
      key.rot = start.rot + d.rotation * 180 / math.pi;
    } else if (c.tool == Tool.move) {
      move();
    } else {
      final a = _toStage(_origin, size) - _worldPivot;
      final b = _toStage(d.localFocalPoint, size) - _worldPivot;
      if (c.tool == Tool.rotate) {
        var turn = (b.direction - a.direction) * 180 / math.pi;
        if (turn > 180) turn -= 360;
        if (turn < -180) turn += 360;
        key.rot = start.rot + turn;
        if (c.snap) key.rot = (key.rot / 15).round() * 15.0;
      } else if (a.distance > 1) {
        final f = b.distance / a.distance;
        key.sx = start.sx * f;
        key.sy = start.sy * f;
      }
    }
    c.changed();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final size = box.biggest;
      final legacy = c.legacy;
      return Stack(
        children: [
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _ptrDown(e, size),
              onPointerMove: (e) => _ptrMove(e, size),
              onPointerUp: (e) => _ptrUp(e, size, cancelled: false),
              onPointerCancel: (e) => _ptrUp(e, size, cancelled: true),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) => _tap(d.localPosition, size),
                onScaleStart: (d) {
                  _checkpointed = false;
                  _begin(d.localFocalPoint, size, d.pointerCount);
                },
                onScaleUpdate: (d) =>
                    legacy ? _updateLegacy(d, size) : _updateModern(d, size),
                onScaleEnd: (_) => _checkpointed = false,
                child: ClipRect(
                  child: CustomPaint(
                    painter: _StagePainter(c, _topLeft(size), _fit(size) * _zoom),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
          if (legacy && (_zoom != 1 || _pan != Offset.zero))
            Positioned(
              right: 6,
              top: 6,
              child: IconButton.filledTonal(
                tooltip: 'Centralizar',
                icon: const Icon(Icons.center_focus_strong),
                onPressed: () => setState(() {
                  _zoom = 1;
                  _pan = Offset.zero;
                }),
              ),
            ),
          if (!legacy) ...[
            Positioned(
              left: 6,
              top: 6,
              child: IgnorePointer(child: _chip(_coords())),
            ),
            Positioned(
              right: 6,
              top: 6,
              child: Row(
                children: [
                  IgnorePointer(child: _chip('${(_zoom * 100).round()}%')),
                  const SizedBox(width: 4),
                  IconButton.filledTonal(
                    tooltip: 'Ajustar a tela',
                    icon: const Icon(Icons.fit_screen),
                    onPressed: () => setState(() {
                      _zoom = 1;
                      _pan = Offset.zero;
                    }),
                  ),
                ],
              ),
            ),
            Positioned(
              left: 6,
              right: 6,
              bottom: 6,
              child: IgnorePointer(child: _chip(_hint())),
            ),
          ],
        ],
      );
    });
  }

  Widget _chip(String text) => DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0x99000000),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text(text, style: const TextStyle(fontSize: 11, color: Colors.white)),
        ),
      );
}

class _StagePainter extends CustomPainter {
  final EditorController c;
  final Offset origin;
  final double k;
  _StagePainter(this.c, this.origin, this.k);

  @override
  void paint(Canvas canvas, Size size) {
    final p = c.project;
    final rect = Rect.fromLTWH(0, 0, p.width.toDouble(), p.height.toDouble());
    canvas.drawColor(const Color(0xFF121014), BlendMode.src);
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    canvas.scale(k);

    if ((p.bg >>> 24) == 0) {
      // xadrez = transparente
      final cell = math.max(p.width, p.height) / 32;
      canvas.drawRect(rect, Paint()..color = const Color(0xFF3A3A40));
      final light = Paint()..color = const Color(0xFF4A4A52);
      for (var y = 0; y * cell < p.height; y++) {
        for (var x = y % 2; x * cell < p.width; x += 2) {
          canvas.drawRect(
              Rect.fromLTWH(x * cell, y * cell, cell, cell).intersect(rect), light);
        }
      }
    } else {
      canvas.drawRect(rect, Paint()..color = Color(p.bg));
    }

    final frame = c.playing ? c.playFrame : c.frame.toDouble();
    if (c.onion && !c.playing) {
      if (c.frame > 0) {
        paintFrame(canvas, p, c.images, c.frame - 1.0,
            alpha: 0.3, tint: const Color(0xAAFF3366));
      }
      if (c.frame < p.length - 1) {
        paintFrame(canvas, p, c.images, c.frame + 1.0,
            alpha: 0.3, tint: const Color(0xAA33CCFF));
      }
    }
    paintFrame(canvas, p, c.images, frame);

    if (c.grid) {
      final line = Paint()
        ..color = const Color(0x55FFFFFF)
        ..strokeWidth = 1 / k;
      for (var i = 1; i < 8; i++) {
        final x = p.width * i / 8, y = p.height * i / 8;
        canvas.drawLine(Offset(x, 0), Offset(x, p.height.toDouble()), line);
        canvas.drawLine(Offset(0, y), Offset(p.width.toDouble(), y), line);
      }
    }

    if (!c.playing) {
      for (final item in p.itemsAt(frame)) {
        if (item.layer.id != c.layerId) continue;
        final w = item.asset.width.toDouble(), h = item.asset.height.toDouble();
        final pts = [(0.0, 0.0), (w, 0.0), (w, h), (0.0, h)].map((q) {
          final r = item.matrix.apply(q.$1, q.$2);
          return Offset(r.x, r.y);
        }).toList();
        final outline = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 / k
          ..color = const Color(0xFFFF4D8D);
        canvas.drawPath(Path()..addPolygon(pts, true), outline);
        final pv = item.matrix.apply(item.layer.px * w, item.layer.py * h);
        canvas.drawCircle(Offset(pv.x, pv.y), 5 / k, Paint()..color = const Color(0xFFFFD54F));
        if (!c.legacy && c.tool == Tool.pivot) {
          // pivô em destaque: anel e mira
          final ring = Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2 / k
            ..color = Colors.white;
          canvas.drawCircle(Offset(pv.x, pv.y), 11 / k, ring);
          canvas.drawLine(Offset(pv.x - 18 / k, pv.y), Offset(pv.x + 18 / k, pv.y), ring);
          canvas.drawLine(Offset(pv.x, pv.y - 18 / k), Offset(pv.x, pv.y + 18 / k), ring);
        }
      }
    }
    canvas.drawRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 / k
          ..color = const Color(0xAAFFFFFF));

    final cur = c.cursor;
    if (!c.legacy && cur != null && !c.playing) {
      // marcador de coordenadas: linhas até as bordas do palco
      final guide = Paint()
        ..strokeWidth = 1 / k
        ..color = const Color(0x88FFD54F);
      canvas.drawLine(Offset(0, cur.dy), Offset(p.width.toDouble(), cur.dy), guide);
      canvas.drawLine(Offset(cur.dx, 0), Offset(cur.dx, p.height.toDouble()), guide);
      if (c.tool == Tool.eraser) {
        final r = AppSettings.instance.eraserSize / 2;
        canvas.drawCircle(
            cur,
            r,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.5 / k
              ..color = Colors.white);
        canvas.drawCircle(
            cur,
            r,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.5 / k
              ..color = Colors.black);
      } else {
        canvas.drawCircle(cur, 4 / k, Paint()..color = const Color(0xFFFFD54F));
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}
