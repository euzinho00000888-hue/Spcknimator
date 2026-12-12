import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../controller.dart';
import '../store.dart';
import '../export.dart';
import '../importer.dart';
import '../models.dart';
import '../native.dart';
import '../psd.dart';
import '../render.dart';
import '../settings.dart';
import '../widgets/stage.dart';
import '../widgets/timeline.dart';
import 'home.dart' show askText, withBusy;

class EditorScreen extends StatefulWidget {
  final Project project;
  const EditorScreen({super.key, required this.project});

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  late final EditorController c = EditorController(widget.project);
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    c.say = _say;
    c.load().catchError((e) => _say('Erro ao abrir imagens: $e')).whenComplete(() {
      if (mounted) setState(() => _loading = false);
    });
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  void _say(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ---------- imagens ----------

  Future<void> _import(bool atlas) async {
    try {
      c.stop();
      final added = atlas ? await importAtlas(c.project) : await importImages(c.project);
      if (added.isEmpty) return;
      await c.load();
      if (!atlas) {
        c.edit(() {
          for (final a in added) {
            // Legacy seleciona o desenho importado; Modern não mexe na seleção
            c.addLayer(a.name, asset: a, select: c.legacy);
          }
        });
      } else {
        c.changed();
        _say('${added.length} peças na biblioteca');
        await _library();
      }
    } catch (e) {
      _say('Falha ao importar: $e');
    }
  }

  Future<void> _importPsd() async {
    try {
      c.stop();
      final picked = await Native.pickFiles('*/*', multiple: false);
      if (picked.isEmpty || !mounted) return;
      final added = await withBusy(context, 'Lendo o PSD...', () async {
        final psd = await decodePsd(await File(picked.first.path).readAsBytes());
        final layers = await psdLayers(c.project, psd, c.frame);
        await c.load();
        c.edit(() {
          c.project.layers.addAll(layers);
          if (c.legacy) c.layerId = layers.last.id;
        });
        return layers.length;
      });
      _say('$added camadas importadas');
    } catch (e) {
      _say('Falha ao importar PSD: $e');
    }
  }

  Future<void> _saveSpck() async {
    try {
      c.stop();
      await Store.save(c.project);
      if (await saveSpck(c.project)) _say('Arquivo .spck salvo');
    } catch (e) {
      _say('Falha ao salvar: $e');
    }
  }

  /// Escolher uma imagem: nova camada ou troca a imagem deste frame.
  Future<void> _library() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: c.project.assets.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24), child: Text('Biblioteca vazia. Importe imagens.'))
            : GridView.builder(
                padding: const EdgeInsets.all(10),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 100, mainAxisSpacing: 8, crossAxisSpacing: 8),
                itemCount: c.project.assets.length,
                itemBuilder: (_, i) {
                  final a = c.project.assets[i];
                  final img = c.images[a.id];
                  return InkWell(
                    onTap: () async {
                      Navigator.pop(sheet);
                      await _useAsset(a);
                    },
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Column(
                          children: [
                            Expanded(
                                child: img == null
                                    ? const Icon(Icons.broken_image)
                                    : RawImage(image: img, fit: BoxFit.contain)),
                            Text(a.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11)),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }

  Future<void> _useAsset(Asset a) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (d) => SimpleDialog(
        title: Text(a.name),
        children: [
          SimpleDialogOption(
              onPressed: () => Navigator.pop(d, 'layer'), child: const Text('Nova camada')),
          if (c.layer != null)
            SimpleDialogOption(
                onPressed: () => Navigator.pop(d, 'swap'),
                child: Text('Trocar imagem de "${c.layer!.name}" neste frame')),
        ],
      ),
    );
    if (choice == 'layer') c.edit(() => c.addLayer(a.name, asset: a));
    if (choice == 'swap') c.editPose((p) => p.assetId = a.id);
  }

  // ---------- propriedades ----------

  Future<void> _properties() async {
    if (c.layer == null) return _say('Crie ou selecione uma camada.');
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      barrierColor: Colors.black12,
      builder: (_) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final l = c.layer;
          if (l == null) return const SizedBox.shrink();
          final p = c.pose;
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(context).size.height * 0.55,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text('${l.name} • frame ${c.frame + 1}',
                      style: Theme.of(context).textTheme.titleMedium),
                  if (p == null)
                    const Text('A camada não tem pose neste frame.')
                  else ...[
                    _number('X', p.x, (q, v) => q.x = v, 10),
                    _number('Y', p.y, (q, v) => q.y = v, 10),
                    _number('Escala X', p.sx, (q, v) => q.sx = v, 0.1),
                    _number('Escala Y', p.sy, (q, v) => q.sy = v, 0.1),
                    _number('Rotação', p.rot, (q, v) => q.rot = v, 15),
                    _number('Opacidade', p.opacity, (q, v) => q.opacity = v.clamp(0.0, 1.0), 0.1),
                    Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton.icon(
                            onPressed: () => c.editPose((q) => q.sx = -q.sx),
                            icon: const Icon(Icons.flip),
                            label: const Text('Espelhar H')),
                        OutlinedButton.icon(
                            onPressed: () => c.editPose((q) => q.sy = -q.sy),
                            icon: const RotatedBox(quarterTurns: 1, child: Icon(Icons.flip)),
                            label: const Text('Espelhar V')),
                        OutlinedButton(
                            onPressed: () => c.editPose((q) {
                                  q.sx = q.sy = q.opacity = 1;
                                  q.rot = 0;
                                }),
                            child: const Text('Resetar')),
                        OutlinedButton(
                            onPressed: () => c.editPose((q) => q.assetId = null),
                            child: const Text('Esvaziar frame')),
                      ],
                    ),
                  ],
                  const Divider(),
                  const Text('Pivô (ponto de giro)'),
                  Wrap(
                    children: [
                      for (final (label, x, y) in const [
                        ('Centro', 0.5, 0.5),
                        ('Topo', 0.5, 0.0),
                        ('Base', 0.5, 1.0),
                        ('Esquerda', 0.0, 0.5),
                        ('Direita', 1.0, 0.5),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(label),
                            selected: l.px == x && l.py == y,
                            onSelected: (_) => c.edit(() {
                              l.px = x;
                              l.py = y;
                            }),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text('Presa a (camada pai)'),
                  DropdownButton<String>(
                    isExpanded: true,
                    value: c.project.layer(l.parentId)?.id ?? '',
                    items: [
                      const DropdownMenuItem(value: '', child: Text('Nenhuma')),
                      for (final o in c.project.layers)
                        if (o.id != l.id && !c.project.isDescendant(o, l))
                          DropdownMenuItem(value: o.id, child: Text(o.name)),
                    ],
                    onChanged: (v) => c.edit(() => l.parentId = v == '' ? null : v),
                  ),
                  const Text('Defina o pai antes de animar: as posições passam a ser relativas a ele.',
                      style: TextStyle(fontSize: 12)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _number(String label, double value, void Function(Pose, double) set, double step) {
    final text = value.toStringAsFixed(step < 1 ? 2 : 1);
    return Row(
      children: [
        SizedBox(width: 90, child: Text(label)),
        IconButton(
            onPressed: () => c.editPose((p) => set(p, value - step)),
            icon: const Icon(Icons.remove)),
        Expanded(
          child: TextButton(
            onPressed: () async {
              final v = await askText(context, label, text);
              final n = double.tryParse((v ?? '').replaceAll(',', '.'));
              if (n != null && n.isFinite) c.editPose((p) => set(p, n));
            },
            child: Text(text),
          ),
        ),
        IconButton(
            onPressed: () => c.editPose((p) => set(p, value + step)), icon: const Icon(Icons.add)),
      ],
    );
  }

  // ---------- menus ----------

  Future<String?> _menu(Map<String, String> options) => showModalBottomSheet<String>(
        context: context,
        builder: (s) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final e in options.entries)
                ListTile(title: Text(e.value), onTap: () => Navigator.pop(s, e.key)),
            ],
          ),
        ),
      );

  Future<void> _frameMenu() async {
    final hasKey = c.layer?.keys.containsKey(c.frame) ?? false;
    final a = await _menu({
      'key': hasKey ? 'Remover keyframe' : 'Adicionar keyframe',
      'blank': 'Keyframe vazio (esconder daqui em diante)',
      if (c.project.interpolate && hasKey) 'ease': 'Curva de movimento (easing)',
      'copy': 'Copiar pose',
      if (c.clipboard != null) 'paste': 'Colar pose',
      if (!c.legacy) 'copyframe': 'Copiar quadro (todas as camadas)',
      if (!c.legacy && c.frameClipboard.isNotEmpty)
        'pasteframe': 'Colar quadro (todas as camadas)',
      'insert': 'Inserir frame depois',
      'dup': 'Duplicar frame (todas as camadas)',
      'delete': 'Apagar frame',
      'label': 'Rótulo / nome da animação aqui',
    });
    switch (a) {
      case 'key':
        c.toggleKey();
      case 'blank':
        c.editPose((p) => p.assetId = null);
      case 'ease':
        final e = await _menu({for (final e in Ease.values) e.name: easeNames[e]!});
        if (e != null) c.editPose((p) => p.ease = Ease.values.byName(e));
      case 'copy':
        c.clipboard = c.pose?.copy();
      case 'paste':
        c.paste();
      case 'copyframe':
        c.copyFrame();
        _say('Quadro ${c.frame + 1} copiado');
      case 'pasteframe':
        c.pasteFrame();
      case 'insert':
        c.insertFrame();
      case 'dup':
        c.insertFrame(duplicate: true);
      case 'delete':
        c.deleteFrame();
      case 'label':
        if (!mounted) return;
        final t = await askText(context, 'Rótulo (vazio apaga)', c.project.labels[c.frame] ?? '');
        if (t == null) return;
        c.edit(() {
          if (t.isEmpty) {
            c.project.labels.remove(c.frame);
          } else {
            c.project.labels[c.frame] = t;
          }
        });
    }
  }

  Future<void> _layerMenu() async {
    final a = await _menu({
      'new': 'Nova camada vazia',
      if (c.layer != null) ...{
        'rename': 'Renomear camada',
        'dup': 'Duplicar camada',
        'up': 'Trazer para frente',
        'down': 'Enviar para trás',
        'delete': 'Apagar camada',
      },
    });
    switch (a) {
      case 'new':
        c.edit(() => c.addLayer('Camada ${c.project.layers.length + 1}'));
      case 'rename':
        if (!mounted) return;
        final l = c.layer!;
        final t = await askText(context, 'Nome da camada', l.name);
        if (t != null && t.isNotEmpty) c.edit(() => l.name = t);
      case 'dup':
        c.duplicateLayer();
      case 'up':
        c.moveLayer(1);
      case 'down':
        c.moveLayer(-1);
      case 'delete':
        c.removeLayer();
    }
  }

  Future<void> _projectMenu() async {
    final a = await _menu({
      'spck': 'Salvar arquivo .spck (para continuar depois)',
      'length': 'Duração (${c.project.length} frames)',
      'fps': 'FPS (${c.project.fps})',
      'bg': 'Cor de fundo',
      'loop': c.loop ? 'Desligar repetição' : 'Ligar repetição',
      'grid': c.grid ? 'Esconder grade' : 'Mostrar grade',
      'snap': c.snap ? 'Desligar encaixe' : 'Ligar encaixe (10 px / 15°)',
      'legacy': c.legacy
          ? 'Legacy: ligado (toque para usar o Modern)'
          : 'Legacy: desligado (toque para ligar o visual original)',
    });
    if (!mounted) return;
    switch (a) {
      case 'spck':
        await _saveSpck();
      case 'length':
        final v = await askText(context, 'Frames (1 a 2000)', '${c.project.length}');
        final n = int.tryParse(v ?? '');
        if (n != null) c.setLength(n);
      case 'fps':
        final v = await askText(context, 'FPS (1 a 60)', '${c.project.fps}');
        final n = int.tryParse(v ?? '');
        if (n != null) c.edit(() => c.project.fps = n.clamp(1, 60));
      case 'bg':
        final v = await _menu({
          '0': 'Transparente',
          '${0xFFFFFFFF}': 'Branco',
          '${0xFF000000}': 'Preto',
          '${0xFF00FF00}': 'Verde (chroma key)',
          '${0xFF87CEEB}': 'Azul céu',
          '${0xFF2B2040}': 'Roxo escuro',
        });
        if (v != null) c.edit(() => c.project.bg = int.parse(v));
      case 'loop':
        c.loop = !c.loop;
      case 'grid':
        c.grid = !c.grid;
        c.select(c.layerId);
      case 'snap':
        c.snap = !c.snap;
      case 'legacy':
        _toggleLegacy();
    }
  }

  void _toggleLegacy() {
    final s = AppSettings.instance;
    s.update(() => s.legacy = !s.legacy);
    c.onModeChanged();
    _say(s.legacy ? 'Legacy ligado: editor igual ao original' : 'Legacy desligado: editor Modern');
  }

  // ---------- exportar ----------

  Future<void> _export() async {
    c.stop();
    final keyframes = c.project.interpolate;
    final kind = await _menu({
      if (keyframes) 'mp4': 'Vídeo MP4',
      if (keyframes) 'spritemap': 'Spritemap (Adobe: Animation.json + spritemap1)',
      'atlas': 'Atlas de frames (PNG + XML Sparrow + JSON)',
      if (!keyframes) 'spritemap': 'Spritemap (Adobe: Animation.json + spritemap1)',
      'png': 'Sequência de PNGs',
      'still': 'Só o frame atual (PNG)',
    });
    if (kind == null) return;
    var scale = 1.0;
    if (kind == 'atlas' || kind == 'png' || kind == 'mp4') {
      final s = await _menu({'1': 'Tamanho 100%', '0.5': 'Tamanho 50%', '0.25': 'Tamanho 25%'});
      if (s == null) return;
      scale = double.parse(s);
    }
    if (!mounted) return;

    final progress = ValueNotifier<double>(0);
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Exportando...'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (_, v, __) => LinearProgressIndicator(value: v),
          ),
        ),
      ),
    );

    var open = true;
    void close() {
      if (open) navigator.pop();
      open = false;
    }

    try {
      void report(double v) => progress.value = v;
      final base = safeName(c.project.name);
      final Map<String, ui.Image> images = c.images;
      bool saved;
      switch (kind) {
        case 'mp4':
          final path = await exportMp4(c.project, images, scale, report);
          close();
          saved = await Native.saveFile(path, '$base.mp4', 'video/mp4');
        case 'atlas':
          final bytes = await exportAtlas(c.project, images, scale, report);
          close();
          saved = await saveBytes(bytes, '$base-atlas.zip', 'application/zip');
        case 'spritemap':
          final bytes = await exportSpritemap(c.project, images, report);
          close();
          saved = await saveBytes(bytes, '$base-spritemap.zip', 'application/zip');
        case 'png':
          final bytes = await exportPngSequence(c.project, images, scale, report);
          close();
          saved = await saveBytes(bytes, '$base-frames.zip', 'application/zip');
        default:
          final img = await renderFrame(c.project, images, c.frame.toDouble());
          final bytes = await pngBytes(img);
          img.dispose();
          close();
          saved = await saveBytes(bytes, '$base-${c.frame + 1}.png', 'image/png');
      }
      if (saved) _say('Arquivo salvo!');
    } catch (e) {
      close();
      _say('Falha ao exportar: $e');
    }
  }

  // ---------- tela ----------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c, AppSettings.instance]),
      builder: (context, _) {
        final modern = !c.legacy;
        final landscape = MediaQuery.of(context).orientation == Orientation.landscape;
        return PopScope(
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) Store.save(c.project);
          },
          child: Scaffold(
          appBar: AppBar(
            toolbarHeight: landscape ? 44 : null,
            title: Text(c.project.name, style: const TextStyle(fontSize: 16)),
            actions: [
              IconButton(
                  tooltip: 'Desfazer',
                  onPressed: c.canUndo ? c.undo : null,
                  icon: const Icon(Icons.undo)),
              IconButton(
                  tooltip: 'Refazer',
                  onPressed: c.canRedo ? c.redo : null,
                  icon: const Icon(Icons.redo)),
              IconButton(
                  tooltip: 'Exportar', onPressed: _export, icon: const Icon(Icons.ios_share)),
              IconButton(tooltip: 'Projeto', onPressed: _projectMenu, icon: const Icon(Icons.tune)),
            ],
          ),
          body: _loading
              ? const Center(child: CircularProgressIndicator())
              : SafeArea(
                  child: Column(
                    children: [
                      Expanded(flex: 3, child: Stage(c)),
                      if (modern && c.tool == Tool.eraser) _eraserBar(),
                      modern ? _modernToolbar() : _toolbar(),
                      Expanded(flex: 2, child: Timeline(c, onKeyMenu: _frameMenu)),
                    ],
                  ),
                ),
          ),
        );
      },
    );
  }

  // ---------- Modern ----------

  Widget _modernToolbar() {
    final primary = Theme.of(context).colorScheme.primary;
    Widget item(IconData icon, String label, VoidCallback? onTap, {bool active = false}) =>
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 60,
            padding: const EdgeInsets.symmetric(vertical: 4),
            decoration: BoxDecoration(
              color: active ? primary.withAlpha(46) : null,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22, color: active ? primary : null),
                const SizedBox(height: 2),
                Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10, color: active ? primary : null)),
              ],
            ),
          ),
        );
    Widget tool(IconData icon, String label, Tool t) =>
        item(icon, label, () => c.setTool(t), active: c.tool == t);
    const gap = SizedBox(height: 28, child: VerticalDivider(width: 12));

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Row(
        children: [
          item(Icons.skip_previous, 'Anterior', () => c.seek(c.frame - 1)),
          item(c.playing ? Icons.pause : Icons.play_arrow, c.playing ? 'Pausar' : 'Tocar',
              c.togglePlay,
              active: true),
          item(Icons.skip_next, 'Próximo', () => c.seek(c.frame + 1)),
          gap,
          tool(Icons.touch_app, 'Selecionar', Tool.select),
          tool(Icons.open_with, 'Mover', Tool.move),
          tool(Icons.zoom_out_map, 'Escala', Tool.scale),
          tool(Icons.rotate_right, 'Girar', Tool.rotate),
          tool(Icons.my_location, 'Pivô', Tool.pivot),
          tool(Icons.cleaning_services, 'Borracha', Tool.eraser),
          tool(Icons.pan_tool, 'Mão', Tool.view),
          gap,
          item(Icons.layers, 'Camadas', _layersPanel),
          PopupMenuButton<String>(
            tooltip: 'Importar',
            onSelected: (v) {
              if (v == 'img') _import(false);
              if (v == 'atlas') _import(true);
              if (v == 'psd') _importPsd();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'img', child: Text('Imagens')),
              PopupMenuItem(value: 'atlas', child: Text('Spritemap (PNG + JSON)')),
              PopupMenuItem(value: 'psd', child: Text('PSD')),
            ],
            child: item(Icons.add_photo_alternate, 'Importar', null),
          ),
          item(Icons.photo_library, 'Biblioteca', _library),
          item(Icons.settings_input_component, 'Ajustes', _properties),
          item(Icons.diamond_outlined, c.project.interpolate ? 'Keyframe' : 'Quadro', _frameMenu),
          item(Icons.animation, 'Cebola', () {
            c.onion = !c.onion;
            c.select(c.layerId);
          }, active: c.onion),
        ],
      ),
    );
  }

  /// Opções da borracha: tamanho, dureza e força.
  Widget _eraserBar() {
    final s = AppSettings.instance;
    Widget slider(String label, String text, double value, double min, double max,
            void Function(double) set) =>
        SizedBox(
          width: 170,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('$label: $text', style: const TextStyle(fontSize: 11)),
              SizedBox(
                height: 28,
                child: Slider(
                  min: min,
                  max: max,
                  value: value < min ? min : (value > max ? max : value),
                  onChanged: (v) => s.update(() => set(v)),
                ),
              ),
            ],
          ),
        );
    final preview = (s.eraserSize / 300 * 36 + 4);
    return SizedBox(
      height: 56,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          SizedBox(
            width: 48,
            child: Center(
              child: Container(
                width: preview,
                height: preview,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white70),
                  color: Colors.white.withAlpha((s.eraserStrength * 90).round()),
                ),
              ),
            ),
          ),
          slider('Tamanho', '${s.eraserSize.round()} px', s.eraserSize, 4, 300,
              (v) => s.eraserSize = v),
          slider('Dureza', '${(s.eraserHardness * 100).round()}%', s.eraserHardness, 0, 1,
              (v) => s.eraserHardness = v),
          slider('Força', '${(s.eraserStrength * 100).round()}%', s.eraserStrength, 0.05, 1,
              (v) => s.eraserStrength = v),
        ],
      ),
    );
  }

  Future<void> _layersPanel() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final layers = c.project.layers;
          final n = layers.length;
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(context).size.height * 0.6,
              child: Column(
                children: [
                  ListTile(
                    title: Text('Camadas ($n)'),
                    subtitle: const Text('Em cima = na frente. Arraste o ≡ para reordenar.'),
                    trailing: FilledButton.icon(
                      onPressed: () => c.edit(() => c.addLayer('Camada ${n + 1}')),
                      icon: const Icon(Icons.add),
                      label: const Text('Nova'),
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: n == 0
                        ? const Center(
                            child: Text('Nenhuma camada. Importe imagens ou toque em Nova.'))
                        : ReorderableListView.builder(
                            buildDefaultDragHandles: false,
                            itemCount: n,
                            onReorder: (oldI, newI) {
                              if (newI > oldI) newI -= 1;
                              c.reorderLayer(n - 1 - oldI, n - 1 - newI);
                            },
                            itemBuilder: (_, i) => _layerTile(layers[n - 1 - i], i),
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _layerTile(Layer l, int index) {
    final selected = l.id == c.layerId;
    final pose = l.poseAt(c.frame.toDouble(), c.project.interpolate);
    final img = c.images[pose?.assetId];
    final String sub;
    if (pose == null || pose.assetId == null) {
      sub = 'sem desenho neste frame';
    } else {
      sub = 'X ${pose.x.round()}  Y ${pose.y.round()}';
    }
    return Material(
      key: ValueKey(l.id),
      color: selected ? Theme.of(context).colorScheme.primary.withAlpha(46) : Colors.transparent,
      child: ListTile(
        onTap: () => c.select(l.id),
        leading: Container(
          width: 44,
          height: 44,
          color: const Color(0xFF3A3A40),
          child: img == null
              ? const Icon(Icons.crop_square, size: 18, color: Colors.white38)
              : RawImage(image: img, fit: BoxFit.contain),
        ),
        title: Text(l.parentId == null ? l.name : '↳ ${l.name}',
            maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: l.visible ? 'Esconder' : 'Mostrar',
              icon: Icon(l.visible ? Icons.visibility : Icons.visibility_off, size: 20),
              onPressed: () => c.edit(() => l.visible = !l.visible),
            ),
            IconButton(
              tooltip: l.locked ? 'Desbloquear' : 'Bloquear',
              icon: Icon(l.locked ? Icons.lock : Icons.lock_open, size: 20),
              onPressed: () => c.edit(() => l.locked = !l.locked),
            ),
            PopupMenuButton<String>(
              onSelected: (a) async {
                c.select(l.id);
                if (a == 'rename') {
                  final t = await askText(context, 'Nome da camada', l.name);
                  if (t != null && t.isNotEmpty) c.edit(() => l.name = t);
                } else if (a == 'dup') {
                  c.duplicateLayer();
                } else if (a == 'delete') {
                  c.removeLayer();
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'rename', child: Text('Renomear')),
                PopupMenuItem(value: 'dup', child: Text('Duplicar')),
                PopupMenuItem(value: 'delete', child: Text('Apagar')),
              ],
            ),
            ReorderableDragStartListener(
              index: index,
              child: const Padding(
                padding: EdgeInsets.all(8),
                child: Icon(Icons.drag_handle),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolbar() {
    Widget button(IconData icon, String tip, VoidCallback onTap, {bool active = false}) =>
        IconButton(
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(icon),
          color: active ? Theme.of(context).colorScheme.primary : null,
        );
    Widget tool(IconData icon, String tip, Tool t) => button(icon, tip, () {
          c.tool = t;
          c.select(c.layerId);
        }, active: c.tool == t);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          button(Icons.skip_previous, 'Frame anterior', () => c.seek(c.frame - 1)),
          button(c.playing ? Icons.pause : Icons.play_arrow, 'Tocar', c.togglePlay, active: true),
          button(Icons.skip_next, 'Próximo frame', () => c.seek(c.frame + 1)),
          const SizedBox(height: 24, child: VerticalDivider()),
          tool(Icons.open_with, 'Mover', Tool.move),
          tool(Icons.zoom_out_map, 'Escala', Tool.scale),
          tool(Icons.rotate_right, 'Girar', Tool.rotate),
          tool(Icons.pan_tool, 'Zoom/mover a tela', Tool.view),
          const SizedBox(height: 24, child: VerticalDivider()),
          button(Icons.add_photo_alternate, 'Importar imagens', () => _import(false)),
          button(Icons.grid_view, 'Importar spritemap', () => _import(true)),
          button(Icons.upload_file, 'Importar PSD', _importPsd),
          button(Icons.photo_library, 'Biblioteca', _library),
          button(Icons.layers, 'Camadas', _layerMenu),
          button(Icons.settings_input_component, 'Propriedades', _properties),
          button(Icons.diamond_outlined, 'Frame / keyframe', _frameMenu),
          button(Icons.animation, 'Papel cebola', () {
            c.onion = !c.onion;
            c.select(c.layerId);
          }, active: c.onion),
        ],
      ),
    );
  }
}
