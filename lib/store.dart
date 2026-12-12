import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'models.dart';
import 'native.dart';
import 'zip.dart';

class Store {
  static String? _root;

  static Future<Directory> root() async {
    _root ??= await Native.filesDir();
    return Directory('$_root/projects').create(recursive: true);
  }

  static Future<Directory> dirOf(String id) async =>
      Directory('${(await root()).path}/$id').create(recursive: true);

  static Future<Directory> tempDir() async {
    final base = (await root()).parent.path;
    final d = Directory('$base/export_tmp');
    if (await d.exists()) await d.delete(recursive: true);
    return d.create(recursive: true);
  }

  static Future<List<Project>> list() async {
    await _queue; // espera gravações pendentes
    final out = <Project>[];
    await for (final e in (await root()).list()) {
      final f = File('${e.path}/project.json');
      if (e is Directory && await f.exists()) {
        try {
          out.add(Project.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>));
        } catch (_) {
          // projeto corrompido: ignora em vez de travar a tela inicial
        }
      }
    }
    out.sort((a, b) => b.updated.compareTo(a.updated));
    return out;
  }

  static Future<void> _queue = Future.value();

  /// Grava em arquivo temporário e renomeia; as gravações são enfileiradas.
  static Future<void> save(Project p) {
    p.updated = DateTime.now().millisecondsSinceEpoch;
    final data = jsonEncode(p.toJson());
    final next = _queue.then((_) async {
      final d = await dirOf(p.id);
      final tmp = File('${d.path}/project.tmp');
      await tmp.writeAsString(data, flush: true);
      await tmp.rename('${d.path}/project.json');
    });
    _queue = next.catchError((_) {});
    return next;
  }

  static Future<void> delete(Project p) async {
    await (await dirOf(p.id)).delete(recursive: true);
  }

  static Future<Project> duplicate(Project p) async {
    final copy = Project.fromJson(jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>)
      ..id = newId()
      ..name = '${p.name} (cópia)';
    final src = await dirOf(p.id), dst = await dirOf(copy.id);
    for (final a in p.assets) {
      await File('${src.path}/${a.file}').copy('${dst.path}/${a.file}');
    }
    await save(copy);
    return copy;
  }

  static Future<ui.Image> decode(List<int> bytes) async {
    final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  }

  /// Guarda um PNG/JPG como asset do projeto.
  static Future<Asset> addAsset(Project p, String name, List<int> bytes) async {
    final img = await decode(bytes);
    final id = newId();
    final asset = Asset(id: id, name: name, file: '$id.img', width: img.width, height: img.height);
    img.dispose();
    await File('${(await dirOf(p.id)).path}/${asset.file}').writeAsBytes(bytes);
    p.assets.add(asset);
    return asset;
  }

  /// Grava em PNG a imagem de um asset editado (borracha).
  static Future<void> writeAssetImage(Project p, Asset a, ui.Image img) async {
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw Exception('Não deu para gerar o PNG');
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    await File('${(await dirOf(p.id)).path}/${a.file}').writeAsBytes(bytes, flush: true);
  }

  /// Tira da lista (e apaga do disco) as imagens criadas por edição que
  /// nenhuma camada usa mais. Só chame ao sair do editor (sem desfazer).
  static void pruneDerived(Project p) {
    final used = <String>{};
    for (final l in p.layers) {
      for (final k in l.keys.values) {
        final id = k.assetId;
        if (id != null) used.add(id);
      }
    }
    final dead = [for (final a in p.assets) if (a.derived && !used.contains(a.id)) a];
    if (dead.isEmpty) return;
    for (final a in dead) {
      p.assets.remove(a);
    }
    dirOf(p.id).then((d) {
      for (final a in dead) {
        File('${d.path}/${a.file}').delete().catchError((_) => File(''));
      }
    });
  }

  static Future<Map<String, ui.Image>> loadImages(Project p) async {
    final d = await dirOf(p.id);
    final out = <String, ui.Image>{};
    for (final a in p.assets) {
      final f = File('${d.path}/${a.file}');
      if (await f.exists()) out[a.id] = await decode(await f.readAsBytes());
    }
    return out;
  }

  static Future<List<int>> backup(Project p) async {
    final d = await dirOf(p.id);
    return zipStore({
      'project.json': utf8.encode(jsonEncode(p.toJson())),
      for (final a in p.assets) a.file: await File('${d.path}/${a.file}').readAsBytes(),
    });
  }

  static Future<Project> restore(List<int> bytes) async {
    final files = unzip(bytes);
    final json = files['project.json'];
    if (json == null) throw const FormatException('Não é um backup do Spcknimator');
    final p = Project.fromJson(jsonDecode(utf8.decode(json)) as Map<String, dynamic>)
      ..id = newId();
    // o nome do arquivo vem do zip: recusa qualquer caminho
    for (final a in p.assets) {
      if (a.file.contains('/') || a.file.contains('\\') || a.file.contains('..')) {
        throw const FormatException('Backup inválido');
      }
    }
    final d = await dirOf(p.id);
    for (final a in p.assets) {
      final data = files[a.file];
      if (data != null) await File('${d.path}/${a.file}').writeAsBytes(data);
    }
    await save(p);
    return p;
  }
}
