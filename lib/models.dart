import 'dart:math' as math;

enum ProjectMode { frame, keyframe }

enum Ease { linear, easeIn, easeOut, easeInOut, back, bounce, elastic, hold }

const easeNames = {
  Ease.linear: 'Linear',
  Ease.easeIn: 'Acelerar',
  Ease.easeOut: 'Desacelerar',
  Ease.easeInOut: 'Suave',
  Ease.back: 'Voltar (back)',
  Ease.bounce: 'Quicar',
  Ease.elastic: 'Elástico',
  Ease.hold: 'Parado até o próximo',
};

double applyEase(Ease e, double t) {
  switch (e) {
    case Ease.linear:
      return t;
    case Ease.easeIn:
      return t * t * t;
    case Ease.easeOut:
      return 1 - math.pow(1 - t, 3).toDouble();
    case Ease.easeInOut:
      return t < 0.5 ? 4 * t * t * t : 1 - math.pow(-2 * t + 2, 3) / 2;
    case Ease.back:
      const c = 1.70158;
      return 1 + (c + 1) * math.pow(t - 1, 3) + c * math.pow(t - 1, 2);
    case Ease.bounce:
      const n = 7.5625, d = 2.75;
      if (t < 1 / d) return n * t * t;
      if (t < 2 / d) {
        final u = t - 1.5 / d;
        return n * u * u + 0.75;
      }
      if (t < 2.5 / d) {
        final u = t - 2.25 / d;
        return n * u * u + 0.9375;
      }
      final u = t - 2.625 / d;
      return n * u * u + 0.984375;
    case Ease.elastic:
      if (t <= 0) return 0;
      if (t >= 1) return 1;
      return math.pow(2, -10 * t).toDouble() * math.sin((t * 10 - 0.75) * 2 * math.pi / 3) + 1;
    case Ease.hold:
      return 0;
  }
}

/// Estado de uma camada num frame. assetId nulo = frame vazio.
class Pose {
  double x, y, sx, sy, rot, opacity;
  String? assetId;
  Ease ease;

  Pose({
    this.x = 0,
    this.y = 0,
    this.sx = 1,
    this.sy = 1,
    this.rot = 0,
    this.opacity = 1,
    this.assetId,
    this.ease = Ease.linear,
  });

  Pose copy() => Pose(
      x: x, y: y, sx: sx, sy: sy, rot: rot, opacity: opacity, assetId: assetId, ease: ease);

  Map<String, dynamic> toJson() => {
        'x': x,
        'y': y,
        'sx': sx,
        'sy': sy,
        'r': rot,
        'o': opacity,
        'a': assetId,
        'e': ease.name,
      };

  factory Pose.fromJson(Map<String, dynamic> j) => Pose(
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        sx: (j['sx'] as num).toDouble(),
        sy: (j['sy'] as num).toDouble(),
        rot: (j['r'] as num).toDouble(),
        opacity: (j['o'] as num).toDouble(),
        assetId: j['a'] as String?,
        ease: Ease.values.firstWhere((e) => e.name == j['e'], orElse: () => Ease.linear),
      );
}

class Asset {
  String id, name, file;
  int width, height;

  /// Criada por edição (borracha). Some se nenhuma camada usar.
  bool derived;

  Asset({
    required this.id,
    required this.name,
    required this.file,
    required this.width,
    required this.height,
    this.derived = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'file': file,
        'w': width,
        'h': height,
        if (derived) 'd': true,
      };

  factory Asset.fromJson(Map<String, dynamic> j) => Asset(
        id: j['id'] as String,
        name: j['name'] as String,
        file: j['file'] as String,
        width: j['w'] as int,
        height: j['h'] as int,
        derived: j['d'] == true,
      );
}

class Layer {
  String id, name;
  bool visible, locked;
  String? parentId;

  /// Pivô relativo à imagem (0..1).
  double px, py;
  Map<int, Pose> keys;

  Layer({
    required this.id,
    required this.name,
    this.visible = true,
    this.locked = false,
    this.parentId,
    this.px = 0.5,
    this.py = 0.5,
    Map<int, Pose>? keys,
  }) : keys = keys ?? {};

  List<int> get sortedFrames => keys.keys.toList()..sort();

  int? keyAtOrBefore(int f) {
    int? best;
    for (final k in keys.keys) {
      if (k <= f && (best == null || k > best)) best = k;
    }
    return best;
  }

  int? keyAfter(int f) {
    int? best;
    for (final k in keys.keys) {
      if (k > f && (best == null || k < best)) best = k;
    }
    return best;
  }

  /// Pose no frame. No modo quadro a quadro não há interpolação.
  Pose? poseAt(double frame, bool interpolate) {
    final a = keyAtOrBefore(frame.floor());
    if (a == null) return null;
    final from = keys[a]!;
    if (!interpolate) return from;
    final b = keyAfter(frame.floor());
    if (b == null || from.ease == Ease.hold) return from;
    final to = keys[b]!;
    if (from.assetId == null) return from;
    final t = applyEase(from.ease, (frame - a) / (b - a));
    double mix(double u, double v) => u + (v - u) * t;
    return Pose(
      x: mix(from.x, to.x),
      y: mix(from.y, to.y),
      sx: mix(from.sx, to.sx),
      sy: mix(from.sy, to.sy),
      rot: mix(from.rot, to.rot),
      opacity: mix(from.opacity, to.opacity).clamp(0.0, 1.0),
      assetId: from.assetId,
      ease: from.ease,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'visible': visible,
        'locked': locked,
        'parent': parentId,
        'px': px,
        'py': py,
        'keys': {for (final f in sortedFrames) '$f': keys[f]!.toJson()},
      };

  factory Layer.fromJson(Map<String, dynamic> j) => Layer(
        id: j['id'] as String,
        name: j['name'] as String,
        visible: j['visible'] as bool,
        locked: j['locked'] as bool,
        parentId: j['parent'] as String?,
        px: (j['px'] as num).toDouble(),
        py: (j['py'] as num).toDouble(),
        keys: {
          for (final e in (j['keys'] as Map<String, dynamic>).entries)
            int.parse(e.key): Pose.fromJson(e.value as Map<String, dynamic>),
        },
      );
}

/// Matriz afim 2D: x' = a*x + c*y + tx ; y' = b*x + d*y + ty
class Mat {
  final double a, b, c, d, tx, ty;
  const Mat(this.a, this.b, this.c, this.d, this.tx, this.ty);

  static const identity = Mat(1, 0, 0, 1, 0, 0);

  factory Mat.pose(Pose p) {
    final r = p.rot * math.pi / 180;
    final cs = math.cos(r), sn = math.sin(r);
    return Mat(cs * p.sx, sn * p.sx, -sn * p.sy, cs * p.sy, p.x, p.y);
  }

  Mat operator *(Mat o) => Mat(
        a * o.a + c * o.b,
        b * o.a + d * o.b,
        a * o.c + c * o.d,
        b * o.c + d * o.d,
        a * o.tx + c * o.ty + tx,
        b * o.tx + d * o.ty + ty,
      );

  Mat translated(double x, double y) => this * Mat(1, 0, 0, 1, x, y);

  math.Point<double> apply(double x, double y) =>
      math.Point(a * x + c * y + tx, b * x + d * y + ty);

  /// Ponto no espaço local, ou null se a matriz for degenerada.
  math.Point<double>? invert(double x, double y) {
    final det = a * d - b * c;
    if (det.abs() < 1e-9) return null;
    final dx = x - tx, dy = y - ty;
    return math.Point((d * dx - c * dy) / det, (-b * dx + a * dy) / det);
  }

  /// Vetor do mundo convertido para o espaço deste pai (sem translação).
  math.Point<double> invertVector(double x, double y) =>
      Mat(a, b, c, d, 0, 0).invert(x, y) ?? const math.Point(0.0, 0.0);
}

/// Uma imagem posicionada num frame.
class DrawItem {
  final Layer layer;
  final Asset asset;
  final Mat matrix; // canto superior esquerdo da imagem -> palco
  final double opacity;
  DrawItem(this.layer, this.asset, this.matrix, this.opacity);
}

class Project {
  String id, name;
  ProjectMode mode;
  int width, height, fps, length;
  int bg; // ARGB; alfa 0 = transparente
  List<Asset> assets;
  List<Layer> layers; // índice 0 = fundo
  Map<int, String> labels;
  int updated;

  Project({
    required this.id,
    required this.name,
    required this.mode,
    this.width = 1280,
    this.height = 720,
    this.fps = 24,
    this.length = 48,
    this.bg = 0,
    List<Asset>? assets,
    List<Layer>? layers,
    Map<int, String>? labels,
    this.updated = 0,
  })  : assets = assets ?? [],
        layers = layers ?? [],
        labels = labels ?? {};

  bool get interpolate => mode == ProjectMode.keyframe;

  Asset? asset(String? id) {
    for (final a in assets) {
      if (a.id == id) return a;
    }
    return null;
  }

  Layer? layer(String? id) {
    for (final l in layers) {
      if (l.id == id) return l;
    }
    return null;
  }

  Mat parentMatrix(Layer l, double frame) {
    var m = Mat.identity;
    final seen = <String>{l.id};
    var p = layer(l.parentId);
    while (p != null && seen.add(p.id)) {
      final pose = p.poseAt(frame, interpolate);
      if (pose != null) m = Mat.pose(pose) * m;
      p = layer(p.parentId);
    }
    return m;
  }

  bool isDescendant(Layer child, Layer of) {
    final seen = <String>{};
    Layer? p = layer(child.parentId);
    while (p != null && seen.add(p.id)) {
      if (p.id == of.id) return true;
      p = layer(p.parentId);
    }
    return false;
  }

  List<DrawItem> itemsAt(double frame) {
    final out = <DrawItem>[];
    for (final l in layers) {
      if (!l.visible) continue;
      final pose = l.poseAt(frame, interpolate);
      if (pose == null) continue;
      final a = asset(pose.assetId);
      if (a == null) continue;
      final m = (parentMatrix(l, frame) * Mat.pose(pose))
          .translated(-l.px * a.width, -l.py * a.height);
      out.add(DrawItem(l, a, m, pose.opacity));
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'mode': mode.name,
        'w': width,
        'h': height,
        'fps': fps,
        'length': length,
        'bg': bg,
        'updated': updated,
        'assets': [for (final a in assets) a.toJson()],
        'layers': [for (final l in layers) l.toJson()],
        'labels': {for (final e in labels.entries) '${e.key}': e.value},
      };

  factory Project.fromJson(Map<String, dynamic> j) => Project(
        id: j['id'] as String,
        name: j['name'] as String,
        mode: j['mode'] == 'keyframe' ? ProjectMode.keyframe : ProjectMode.frame,
        width: j['w'] as int,
        height: j['h'] as int,
        fps: j['fps'] as int,
        length: j['length'] as int,
        bg: j['bg'] as int,
        updated: (j['updated'] as int?) ?? 0,
        assets: [
          for (final a in j['assets'] as List) Asset.fromJson(a as Map<String, dynamic>)
        ],
        layers: [
          for (final l in j['layers'] as List) Layer.fromJson(l as Map<String, dynamic>)
        ],
        labels: {
          for (final e in (j['labels'] as Map<String, dynamic>).entries)
            int.parse(e.key): e.value as String,
        },
      );
}

int _seq = 0;
String newId() => '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_seq++}';
