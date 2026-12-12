import 'package:flutter/material.dart';

import '../controller.dart';
import '../models.dart';
import '../render.dart';

const _cellW = 22.0;
const _rowH = 34.0;
const _headH = 28.0;
const _namesW = 132.0;

class Timeline extends StatefulWidget {
  final EditorController c;
  final void Function() onKeyMenu;
  const Timeline(this.c, {super.key, required this.onKeyMenu});

  @override
  State<Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<Timeline> {
  final _scroll = ScrollController();
  final _stripScroll = ScrollController();
  int _lastFrame = -1;
  double _stripExtent = 60;

  EditorController get c => widget.c;

  @override
  void dispose() {
    _scroll.dispose();
    _stripScroll.dispose();
    super.dispose();
  }

  /// Mantém o cursor visível.
  void _follow() {
    if (c.frame == _lastFrame) return;
    _lastFrame = c.frame;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final x = c.frame * _cellW;
      final view = _scroll.position.viewportDimension;
      if (x < _scroll.offset || x + _cellW > _scroll.offset + view) {
        _scroll.jumpTo((x - view / 3).clamp(0.0, _scroll.position.maxScrollExtent));
      }
      if (!c.legacy && _stripScroll.hasClients) {
        final sx = c.frame * _stripExtent;
        final sv = _stripScroll.position.viewportDimension;
        if (sx < _stripScroll.offset || sx + _stripExtent > _stripScroll.offset + sv) {
          _stripScroll
              .jumpTo((sx - sv / 2).clamp(0.0, _stripScroll.position.maxScrollExtent));
        }
      }
    });
  }

  void _hit(Offset pos, List<Layer> rows) {
    c.seek((pos.dx / _cellW).floor());
    final row = ((pos.dy - _headH) / _rowH).floor();
    if (pos.dy >= _headH && row >= 0 && row < rows.length) c.select(rows[row].id);
  }

  @override
  Widget build(BuildContext context) {
    _follow();
    final rows = c.project.layers.reversed.toList(); // frente em cima
    final height = _headH + rows.length * _rowH;
    return Column(
      children: [
        if (c.legacy)
          SizedBox(
            height: 30,
            child: Slider(
              min: 0,
              max: c.project.length > 1 ? c.project.length - 1.0 : 1,
              value: c.project.length > 1 ? c.frame.toDouble() : 0,
              onChanged: (v) => c.seek(v.round()),
            ),
          )
        else ...[
          _actions(),
          _strip(),
        ],
        Expanded(
          child: SingleChildScrollView(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: _namesW,
                  child: Column(
                    children: [
                      SizedBox(
                        height: _headH,
                        child: Center(child: Text('${c.frame + 1} / ${c.project.length}')),
                      ),
                      for (final l in rows) _name(l),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    child: GestureDetector(
                      onTapUp: (d) => _hit(d.localPosition, rows),
                      onLongPressStart: (d) {
                        _hit(d.localPosition, rows);
                        widget.onKeyMenu();
                      },
                      child: CustomPaint(
                        size: Size(c.project.length * _cellW, height),
                        painter: _TimelinePainter(c, rows),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ---------- Modern: ações e faixa de frames ----------

  Widget _actions() {
    Widget b(IconData icon, String label, VoidCallback? onTap) => TextButton.icon(
          onPressed: onTap,
          icon: Icon(icon, size: 16),
          label: Text(label, style: const TextStyle(fontSize: 11)),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(0, 32),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        );
    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          b(Icons.add_box_outlined, 'Inserir', () {
            c.stop();
            c.insertFrame();
          }),
          b(Icons.control_point_duplicate, 'Duplicar', () {
            c.stop();
            c.insertFrame(duplicate: true);
          }),
          b(Icons.copy, 'Copiar', () {
            c.stop();
            c.copyFrame();
            c.say?.call('Quadro ${c.frame + 1} copiado');
          }),
          b(Icons.paste, 'Colar', c.frameClipboard.isEmpty
              ? null
              : () {
                  c.stop();
                  c.pasteFrame();
                }),
          b(Icons.delete_outline, 'Apagar', () {
            c.stop();
            c.deleteFrame();
          }),
          b(Icons.more_horiz, 'Mais', widget.onKeyMenu),
        ],
      ),
    );
  }

  /// Miniaturas de todos os frames. Toque para ir, segure para o menu.
  Widget _strip() {
    final p = c.project;
    const cellH = 52.0;
    final cellW = (cellH * p.width / p.height).clamp(36.0, 92.0);
    _stripExtent = cellW + 6;
    final pink = Theme.of(context).colorScheme.primary;
    return SizedBox(
      height: cellH + 26,
      child: ListView.builder(
        controller: _stripScroll,
        scrollDirection: Axis.horizontal,
        itemCount: p.length,
        itemExtent: _stripExtent,
        itemBuilder: (_, i) {
          final selected = i == c.frame;
          final hasKey = p.layers.any((l) => l.keys.containsKey(i));
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => c.seek(i),
            onLongPress: () {
              c.seek(i);
              widget.onKeyMenu();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Column(
                children: [
                  Container(
                    decoration: BoxDecoration(
                      border: Border.all(
                          color: selected ? pink : Colors.white24, width: selected ? 2 : 1),
                    ),
                    child: SizedBox(
                      width: cellW,
                      height: cellH,
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: RepaintBoundary(
                              child: CustomPaint(painter: _ThumbPainter(c, i, c.rev)),
                            ),
                          ),
                          if (hasKey)
                            const Positioned(
                              right: 2,
                              top: 2,
                              child: Icon(Icons.circle, size: 7, color: Color(0xFFFFD54F)),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Text('${i + 1}',
                      style: TextStyle(
                          fontSize: 10, color: selected ? pink : Colors.white70)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _name(Layer l) {
    final selected = l.id == c.layerId;
    Widget icon(IconData data, VoidCallback onTap) =>
        InkWell(onTap: onTap, child: Padding(padding: const EdgeInsets.all(4), child: Icon(data, size: 16)));
    return Container(
      height: _rowH,
      color: selected ? const Color(0x44FF4D8D) : null,
      child: Row(
        children: [
          icon(l.visible ? Icons.visibility : Icons.visibility_off,
              () => c.edit(() => l.visible = !l.visible)),
          icon(l.locked ? Icons.lock : Icons.lock_open, () => c.edit(() => l.locked = !l.locked)),
          Expanded(
            child: InkWell(
              onTap: () => c.select(l.id),
              child: Text(
                l.parentId == null ? l.name : '↳ ${l.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThumbPainter extends CustomPainter {
  final EditorController c;
  final int frame, rev;
  _ThumbPainter(this.c, this.frame, this.rev);

  @override
  void paint(Canvas canvas, Size size) {
    final p = c.project;
    canvas.clipRect(Offset.zero & size);
    final transparent = (p.bg >>> 24) == 0;
    canvas.drawRect(Offset.zero & size,
        Paint()..color = transparent ? const Color(0xFF3A3A40) : Color(p.bg));
    canvas.scale(size.width / p.width, size.height / p.height);
    paintFrame(canvas, p, c.images, frame.toDouble());
  }

  @override
  bool shouldRepaint(covariant _ThumbPainter old) =>
      old.rev != rev || old.frame != frame || old.c != c;
}

class _TimelinePainter extends CustomPainter {
  final EditorController c;
  final List<Layer> rows;
  _TimelinePainter(this.c, this.rows);

  void _text(Canvas canvas, String s, Offset at, Color color) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontSize: 10, color: color)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final p = c.project;
    final line = Paint()..color = const Color(0x22FFFFFF);
    for (var f = 0; f < p.length; f++) {
      final x = f * _cellW;
      if (f % p.fps == 0) {
        canvas.drawRect(Rect.fromLTWH(x, 0, 2, size.height), Paint()..color = const Color(0x55FFFFFF));
      }
      canvas.drawLine(Offset(x, _headH), Offset(x, size.height), line);
      if (f == 0 || (f + 1) % 5 == 0) {
        _text(canvas, '${f + 1}', Offset(x + 3, 14), Colors.white70);
      }
    }
    for (final e in p.labels.entries) {
      _text(canvas, '⚑${e.value}', Offset(e.key * _cellW + 2, 0), const Color(0xFFFFD54F));
    }
    final fill = Paint()..color = const Color(0xFFE8E0FF);
    final ring = Paint()
      ..color = const Color(0xFFE8E0FF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (var r = 0; r < rows.length; r++) {
      final y = _headH + r * _rowH;
      final l = rows[r];
      canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
      final frames = l.sortedFrames;
      for (var i = 0; i < frames.length; i++) {
        final f = frames[i];
        final next = i + 1 < frames.length ? frames[i + 1] : p.length;
        final key = l.keys[f]!;
        final tween = p.interpolate && i + 1 < frames.length && key.ease != Ease.hold;
        if (key.assetId != null) {
          canvas.drawRect(
              Rect.fromLTWH(f * _cellW + 1, y + 8, (next - f) * _cellW - 2, _rowH - 16),
              Paint()..color = tween ? const Color(0x6633CCFF) : const Color(0x55A98BFF));
        }
        final center = Offset(f * _cellW + _cellW / 2, y + _rowH / 2);
        canvas.drawCircle(center, 5, key.assetId == null ? ring : fill);
      }
    }
    canvas.drawRect(Rect.fromLTWH(c.frame * _cellW, 0, _cellW, size.height),
        Paint()..color = const Color(0x44FF4D8D));
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}
