import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'models.dart';
import 'settings.dart';
import 'store.dart';

/// move/scale/rotate/view existiam desde a 1.0. select, pivot e eraser
/// só aparecem no editor Modern.
enum Tool { move, scale, rotate, view, select, pivot, eraser }

/// Estado do editor: seleção, frame atual, edição, desfazer e reprodução.
class EditorController extends ChangeNotifier {
  Project project;
  Map<String, ui.Image> images = {};
  String? layerId;
  int frame = 0;
  double playFrame = 0;
  bool playing = false;
  bool loop = true;
  bool onion = false;
  bool grid = false;
  bool snap = false;
  Tool tool = Tool.move;
  Pose? clipboard;

  /// Copiar/colar quadro inteiro (todas as camadas). Modern.
  Map<String, Pose> frameClipboard = {};

  /// Muda a cada alteração; as miniaturas dos frames usam para se redesenhar.
  int rev = 0;

  /// Posição do dedo no palco (coordenadas do projeto). Modern.
  ui.Offset? cursor;

  /// A tela liga isto a uma mensagem na parte de baixo.
  void Function(String)? say;

  final List<String> _undo = [];
  final List<String> _redo = [];
  Timer? _saveTimer;
  Timer? _playTimer;
  bool _disposed = false;

  EditorController(this.project) {
    // Legacy abre com a última camada selecionada, como sempre foi.
    // No Modern nada vem selecionado: você escolhe tocando no desenho.
    if (legacy && project.layers.isNotEmpty) layerId = project.layers.last.id;
  }

  bool get legacy => AppSettings.instance.legacy;

  /// Chame depois de ligar/desligar o Legacy com o editor aberto.
  void onModeChanged() {
    if (legacy) {
      if (tool == Tool.select || tool == Tool.pivot || tool == Tool.eraser) tool = Tool.move;
      cursor = null;
      if (layerId == null && project.layers.isNotEmpty) layerId = project.layers.last.id;
    }
    notifyListeners();
  }

  void setTool(Tool t) {
    tool = t;
    notifyListeners();
  }

  void setCursor(ui.Offset? o) {
    cursor = o;
    notifyListeners();
  }

  Layer? get layer => project.layer(layerId);
  Pose? get pose => layer?.poseAt(frame.toDouble(), project.interpolate);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  Future<void> load() async {
    final loaded = await Store.loadImages(project);
    if (_disposed) {
      for (final i in loaded.values) {
        i.dispose();
      }
      return;
    }
    // imagem editada cujo arquivo ainda está sendo gravado: mantém a da memória
    for (final a in project.assets) {
      final mine = images[a.id];
      if (!loaded.containsKey(a.id) && mine != null) loaded[a.id] = mine.clone();
    }
    for (final i in images.values) {
      i.dispose();
    }
    images = loaded;
    rev++;
    notifyListeners();
  }

  /// Chame ANTES de mudar o projeto.
  void checkpoint() {
    _undo.add(jsonEncode(project.toJson()));
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
  }

  /// Chame DEPOIS de mudar o projeto.
  void changed() {
    rev++;
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), () => Store.save(project));
  }

  void edit(void Function() fn) {
    checkpoint();
    fn();
    changed();
  }

  void _swap(List<String> from, List<String> to) {
    if (from.isEmpty) return;
    to.add(jsonEncode(project.toJson()));
    final old = Project.fromJson(jsonDecode(from.removeLast()) as Map<String, dynamic>);
    // assets importados continuam na biblioteca mesmo ao desfazer
    for (final a in project.assets) {
      if (old.asset(a.id) == null) old.assets.add(a);
    }
    project = old;
    if (layer == null && (legacy || layerId != null)) {
      layerId = project.layers.isEmpty ? null : project.layers.last.id;
    }
    frame = frame.clamp(0, project.length - 1);
    changed();
  }

  void undo() => _swap(_undo, _redo);
  void redo() => _swap(_redo, _undo);

  void seek(int f) {
    stop();
    frame = f.clamp(0, project.length - 1);
    notifyListeners();
  }

  void select(String? id) {
    layerId = id;
    notifyListeners();
  }

  void togglePlay() {
    if (playing) {
      stop();
      notifyListeners();
      return;
    }
    playing = true;
    final start = (frame >= project.length - 1) ? 0 : frame;
    final clock = Stopwatch()..start();
    _playTimer = Timer.periodic(const Duration(milliseconds: 15), (_) {
      var f = start + clock.elapsedMicroseconds * project.fps / 1e6;
      if (f >= project.length) {
        if (loop) {
          f %= project.length;
        } else {
          stop();
          f = project.length - 1.0;
        }
      }
      playFrame = f;
      frame = f.floor().clamp(0, project.length - 1);
      notifyListeners();
    });
    notifyListeners();
  }

  void stop() {
    _playTimer?.cancel();
    _playTimer = null;
    playing = false;
  }

  /// Devolve o keyframe do frame atual, criando um a partir da pose visível.
  Pose? keyForEdit() {
    final l = layer;
    if (l == null || l.locked) return null;
    final existing = l.keys[frame];
    if (existing != null) return existing;
    final current = l.poseAt(frame.toDouble(), project.interpolate);
    final next = current?.copy() ??
        Pose(x: project.width / 2, y: project.height / 2);
    l.keys[frame] = next;
    return next;
  }

  void editPose(void Function(Pose) fn) {
    final l = layer;
    if (l == null || l.locked) return;
    edit(() => fn(keyForEdit()!));
  }

  Layer addLayer(String name, {Asset? asset, bool select = true}) {
    final l = Layer(id: newId(), name: name);
    if (asset != null) {
      l.keys[frame] = Pose(x: project.width / 2, y: project.height / 2, assetId: asset.id);
    }
    project.layers.add(l);
    if (select) layerId = l.id;
    return l;
  }

  void duplicateLayer() {
    final l = layer;
    if (l == null) return;
    edit(() {
      final copy = Layer.fromJson(l.toJson())
        ..id = newId()
        ..name = '${l.name} cópia';
      project.layers.insert(project.layers.indexOf(l) + 1, copy);
      layerId = copy.id;
    });
  }

  void removeLayer() {
    final l = layer;
    if (l == null) return;
    edit(() {
      project.layers.remove(l);
      for (final other in project.layers) {
        if (other.parentId == l.id) other.parentId = l.parentId;
      }
      layerId = project.layers.isEmpty ? null : project.layers.last.id;
    });
  }

  void moveLayer(int delta) {
    final l = layer;
    if (l == null) return;
    final i = project.layers.indexOf(l);
    final j = (i + delta).clamp(0, project.layers.length - 1);
    if (i == j) return;
    edit(() {
      project.layers.removeAt(i);
      project.layers.insert(j, l);
    });
  }

  /// Troca a ordem pelos índices de project.layers (0 = fundo).
  void reorderLayer(int from, int to) {
    final n = project.layers.length;
    if (from == to || from < 0 || to < 0 || from >= n || to >= n) return;
    edit(() {
      final l = project.layers.removeAt(from);
      project.layers.insert(to, l);
    });
  }

  /// Desloca keyframes e rótulos a partir de um frame.
  void _shift(int from, int delta) {
    for (final l in project.layers) {
      l.keys = {
        for (final e in l.keys.entries) (e.key >= from ? e.key + delta : e.key): e.value
      };
    }
    project.labels = {
      for (final e in project.labels.entries) (e.key >= from ? e.key + delta : e.key): e.value
    };
  }

  void insertFrame({bool duplicate = false}) {
    edit(() {
      final poses = {
        for (final l in project.layers)
          l.id: l.poseAt(frame.toDouble(), project.interpolate)?.copy()
      };
      _shift(frame + 1, 1);
      project.length++;
      frame++;
      if (duplicate) {
        for (final l in project.layers) {
          final p = poses[l.id];
          if (p != null) l.keys[frame] = p;
        }
      }
    });
  }

  void deleteFrame() {
    if (project.length <= 1) return;
    edit(() {
      for (final l in project.layers) {
        final removed = l.keys.remove(frame);
        // o keyframe continua valendo para os frames seguintes
        if (removed != null && frame + 1 < project.length && !l.keys.containsKey(frame + 1)) {
          l.keys[frame + 1] = removed;
        }
      }
      project.labels.remove(frame);
      _shift(frame + 1, -1);
      project.length--;
      frame = frame.clamp(0, project.length - 1);
    });
  }

  void toggleKey() {
    final l = layer;
    if (l == null || l.locked) return;
    edit(() {
      if (l.keys.containsKey(frame)) {
        l.keys.remove(frame);
      } else {
        keyForEdit();
      }
    });
  }

  void paste() {
    final l = layer, c = clipboard;
    if (l == null || c == null || l.locked) return;
    edit(() => l.keys[frame] = c.copy());
  }

  /// No quadro a quadro, para editar só este frame: fixa o frame seguinte
  /// com a pose que ele tem agora. Chame ANTES de mexer no keyframe daqui.
  void _isolate(Layer l) {
    if (project.interpolate || frame + 1 >= project.length) return;
    if (l.keys.containsKey(frame + 1)) return;
    final next = l.poseAt(frame + 1.0, false);
    if (next != null) l.keys[frame + 1] = next.copy();
  }

  /// Copia o quadro atual: a pose de todas as camadas.
  void copyFrame() {
    final out = <String, Pose>{};
    for (final l in project.layers) {
      final p = l.poseAt(frame.toDouble(), project.interpolate);
      if (p != null) out[l.id] = p.copy();
    }
    frameClipboard = out;
    notifyListeners();
  }

  /// Cola o quadro copiado neste frame (camadas bloqueadas ficam como estão).
  void pasteFrame() {
    if (frameClipboard.isEmpty) return;
    edit(() {
      for (final e in frameClipboard.entries) {
        final l = project.layer(e.key);
        if (l == null || l.locked) continue;
        _isolate(l);
        l.keys[frame] = e.value.copy();
      }
    });
  }

  /// Move o pivô da camada sem mudar o visual: cada keyframe é compensado.
  /// Chame checkpoint() antes e changed() depois.
  void setPivot(Layer l, double nx, double ny) {
    final dpx = nx - l.px, dpy = ny - l.py;
    for (final k in l.keys.values) {
      final a = project.asset(k.assetId);
      if (a == null) continue;
      final m = Mat.pose(k);
      final dx = dpx * a.width, dy = dpy * a.height;
      k.x += m.a * dx + m.c * dy;
      k.y += m.b * dx + m.d * dy;
    }
    l.px = nx;
    l.py = ny;
  }

  // ---------- borracha ----------

  ui.Image? _eraseBase;
  Asset? _eraseAsset;
  ui.Path? _erasePath;
  Mat? _eraseMat;
  double _eraseScale = 1;
  math.Point<double>? _eraseLast;

  bool get erasing => _eraseAsset != null;

  /// Começa a apagar no ponto (coordenadas do palco). A imagem apagada vira
  /// um asset novo, então outros frames e camadas com a mesma imagem não mudam.
  bool eraseBegin(ui.Offset stage) {
    if (erasing) return false;
    final l = layer;
    if (l == null) {
      say?.call('Selecione uma camada para apagar.');
      return false;
    }
    if (l.locked) {
      say?.call('A camada está bloqueada.');
      return false;
    }
    DrawItem? item;
    for (final it in project.itemsAt(frame.toDouble())) {
      if (it.layer.id == l.id) item = it;
    }
    final img = item == null ? null : images[item.asset.id];
    if (item == null || img == null) {
      say?.call('Esta camada está vazia ou escondida neste frame.');
      return false;
    }
    final start = item.matrix.invert(stage.dx, stage.dy);
    if (start == null) return false;

    checkpoint();
    _isolate(l);
    final id = newId();
    final asset = Asset(
      id: id,
      name: '${item.asset.name} (editado)',
      file: '$id.img',
      width: item.asset.width,
      height: item.asset.height,
      derived: true,
    );
    project.assets.add(asset);
    keyForEdit()!.assetId = id;

    final det = (item.matrix.a * item.matrix.d - item.matrix.b * item.matrix.c).abs();
    _eraseScale = det < 1e-12 ? 1 : math.sqrt(det);
    _eraseBase = img;
    _eraseAsset = asset;
    _eraseMat = item.matrix;
    _eraseLast = start;
    _erasePath = ui.Path()
      ..moveTo(start.x, start.y)
      ..lineTo(start.x + 0.01, start.y);
    _eraseRender();
    notifyListeners();
    return true;
  }

  void eraseMove(ui.Offset stage) {
    final m = _eraseMat, path = _erasePath, last = _eraseLast;
    if (m == null || path == null || last == null) return;
    final p = m.invert(stage.dx, stage.dy);
    if (p == null) return;
    final dx = p.x - last.x, dy = p.y - last.y;
    if (dx * dx + dy * dy < 1) return;
    path.lineTo(p.x, p.y);
    _eraseLast = p;
    _eraseRender();
    notifyListeners();
  }

  /// Refaz a imagem editada: imagem de antes do traço + o traço inteiro.
  void _eraseRender() {
    final base = _eraseBase, asset = _eraseAsset, path = _erasePath;
    if (base == null || asset == null || path == null) return;
    final s = AppSettings.instance;
    final radius = (s.eraserSize / 2) / _eraseScale;
    final strength = math.max(0.05, math.min(1.0, s.eraserStrength));
    final soft = 1 - math.max(0.0, math.min(1.0, s.eraserHardness));

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.drawImage(base, ui.Offset.zero, ui.Paint());
    final paint = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round
      ..strokeWidth = radius * 2
      ..isAntiAlias = true
      ..blendMode = ui.BlendMode.dstOut
      ..color = ui.Color.fromRGBO(0, 0, 0, strength);
    if (soft > 0.02) {
      paint.maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, radius * soft * 0.6);
    }
    canvas.drawPath(path, paint);
    final picture = rec.endRecording();
    final out = picture.toImageSync(asset.width, asset.height);
    picture.dispose();

    rev++;
    final old = images[asset.id];
    images[asset.id] = out;
    if (old != null) {
      // só descarta depois que as telas trocarem para a imagem nova
      SchedulerBinding.instance.addPostFrameCallback((_) => old.dispose());
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  Future<void> eraseEnd() async {
    final asset = _eraseAsset;
    if (asset == null) return;
    _eraseAsset = null;
    _eraseBase = null;
    _erasePath = null;
    _eraseMat = null;
    _eraseLast = null;
    final img = images[asset.id];
    if (img != null) {
      try {
        await Store.writeAssetImage(project, asset, img);
      } catch (e) {
        say?.call('Falha ao gravar o que foi apagado: $e');
      }
    }
    if (!_disposed) changed();
  }

  void setLength(int n) {
    edit(() {
      project.length = n.clamp(1, 2000);
      for (final l in project.layers) {
        l.keys.removeWhere((f, _) => f >= project.length);
      }
      project.labels.removeWhere((f, _) => f >= project.length);
      frame = frame.clamp(0, project.length - 1);
    });
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    _saveTimer?.cancel();
    Store.pruneDerived(project);
    Store.save(project);
    for (final i in images.values) {
      i.dispose();
    }
    super.dispose();
  }
}
