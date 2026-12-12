import 'dart:typed_data';
import 'dart:ui' as ui;

import 'models.dart';

Float64List matrix4(Mat m) => Float64List.fromList([
      m.a, m.b, 0, 0, //
      m.c, m.d, 0, 0, //
      0, 0, 1, 0, //
      m.tx, m.ty, 0, 1,
    ]);

/// O mesmo desenho é usado pelo palco e pelos exportadores.
void paintFrame(
  ui.Canvas canvas,
  Project p,
  Map<String, ui.Image> images,
  double frame, {
  double alpha = 1,
  ui.Color? tint,
}) {
  for (final item in p.itemsAt(frame)) {
    final img = images[item.asset.id];
    if (img == null) continue;
    final paint = ui.Paint()
      ..filterQuality = ui.FilterQuality.medium
      ..isAntiAlias = true
      ..color = ui.Color.fromRGBO(255, 255, 255, (item.opacity * alpha).clamp(0.0, 1.0));
    if (tint != null) paint.colorFilter = ui.ColorFilter.mode(tint, ui.BlendMode.srcATop);
    canvas.save();
    canvas.transform(matrix4(item.matrix));
    canvas.drawImage(img, ui.Offset.zero, paint);
    canvas.restore();
  }
}

/// Renderiza um frame numa imagem. O chamador deve dar dispose().
Future<ui.Image> renderFrame(
  Project p,
  Map<String, ui.Image> images,
  double frame, {
  int? outW,
  int? outH,
  int? background,
}) async {
  final w = outW ?? p.width, h = outH ?? p.height;
  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec);
  if (background != null) {
    canvas.drawColor(ui.Color(background), ui.BlendMode.src);
  }
  canvas.scale(w / p.width, h / p.height);
  canvas.clipRect(ui.Rect.fromLTWH(0, 0, p.width.toDouble(), p.height.toDouble()));
  paintFrame(canvas, p, images, frame);
  final picture = rec.endRecording();
  final img = await picture.toImage(w, h);
  picture.dispose();
  return img;
}

Future<Uint8List> pngBytes(ui.Image img) async =>
    (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
