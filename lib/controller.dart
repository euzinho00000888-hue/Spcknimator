import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'store.dart';

enum Tool { move, scale, rotate, view }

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

  final List<String> _undo = [];
  final List<String> _redo = [];
  Timer? _saveTimer;
  Timer? _playTimer;
  bool _disposed = false;

  EditorController(this.project) {
    if (project.layers.isNotEmpty) layerId = project.layers.last.id;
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
    for (final i in images.values) {
      i.dispose();
    }
    images = loaded;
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
    if (layer == null) layerId = project.layers.isEmpty ? null : project.layers.last.id;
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

  Layer addLayer(String name, {Asset? asset}) {
    final l = Layer(id: newId(), name: name);
    if (asset != null) {
      l.keys[frame] = Pose(x: project.width / 2, y: project.height / 2, assetId: asset.id);
    }
    project.layers.add(l);
    layerId = l.id;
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
    Store.save(project);
    for (final i in images.values) {
      i.dispose();
    }
    super.dispose();
  }
}
