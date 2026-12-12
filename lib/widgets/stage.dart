import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../controller.dart';
import '../models.dart';
import '../render.dart';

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

  void _update(ScaleUpdateDetails d, Size size) {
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
      return Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) => _tap(d.localPosition, size),
              onScaleStart: (d) {
                _checkpointed = false;
                _begin(d.localFocalPoint, size, d.pointerCount);
              },
              onScaleUpdate: (d) => _update(d, size),
              onScaleEnd: (_) => _checkpointed = false,
              child: ClipRect(
                child: CustomPaint(
                  painter: _StagePainter(c, _topLeft(size), _fit(size) * _zoom),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
          if (_zoom != 1 || _pan != Offset.zero)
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
        ],
      );
    });
  }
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
      }
    }
    canvas.drawRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 / k
          ..color = const Color(0xAAFFFFFF));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}
