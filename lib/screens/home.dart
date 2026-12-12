import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../export.dart';
import '../fla/fla.dart';
import '../importer.dart';
import '../models.dart';
import '../native.dart';
import '../psd.dart';
import '../settings.dart';
import '../store.dart';
import 'editor.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<Project>? _projects;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final list = await Store.list();
    if (mounted) setState(() => _projects = list);
  }

  void _say(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _open(Project p) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => EditorScreen(project: p)));
    await _reload();
  }

  Future<void> _create() async {
    final p = await showDialog<Project>(context: context, builder: (_) => const _NewProject());
    if (p == null) return;
    await Store.save(p);
    await _open(p);
  }

  /// Abre um .spck salvo antes, ou cria um projeto a partir de um PSD ou FLA.
  Future<void> _openFile() async {
    try {
      final picked = await Native.pickFiles('*/*', multiple: false);
      if (picked.isEmpty || !mounted) return;
      final Uint8List bytes = await File(picked.first.path).readAsBytes();
      if (!mounted) return;
      final isPsd = bytes.length > 4 && String.fromCharCodes(bytes.sublist(0, 4)) == '8BPS';
      if (isOldFla(bytes)) {
        _say('Este .fla é antigo (CS4 ou anterior). Abra no Animate e salve de novo.');
        return;
      }
      final xfl = isPsd ? null : readXfl(bytes);
      final Project? project;
      if (isPsd) {
        project = await _fromPsd(bytes, picked.first.name);
      } else if (xfl != null) {
        project = await _fromFla(xfl, picked.first.name);
      } else {
        project = await withBusy(context, 'Abrindo...', () => Store.restore(bytes));
      }
      if (project != null && mounted) await _open(project);
    } catch (e) {
      _say('Não deu para abrir: $e');
    }
  }

  Future<Project?> _fromFla(Map<String, List<int>> files, String fileName) async {
    final result =
        await withBusy(context, 'Lendo o FLA...', () => importFla(files, fileName));
    if (result.warnings.isNotEmpty && mounted) {
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Importado com avisos'),
          content: SingleChildScrollView(child: Text(result.warnings.join('\n\n'))),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
    }
    return result.project;
  }

  Future<Project?> _fromPsd(Uint8List bytes, String fileName) async {
    final mode = await showDialog<ProjectMode>(
      context: context,
      builder: (d) => SimpleDialog(
        title: const Text('Projeto a partir do PSD'),
        children: [
          SimpleDialogOption(
              onPressed: () => Navigator.pop(d, ProjectMode.frame),
              child: const Text('Quadro a quadro')),
          SimpleDialogOption(
              onPressed: () => Navigator.pop(d, ProjectMode.keyframe),
              child: const Text('Keyframes')),
        ],
      ),
    );
    if (mode == null || !mounted) return null;
    return withBusy(context, 'Lendo o PSD...', () async {
      final psd = await decodePsd(bytes);
      final p = Project(
        id: newId(),
        name: fileName.replaceAll(RegExp(r'\.[^.]+$'), ''),
        mode: mode,
        width: psd.width,
        height: psd.height,
      );
      p.layers.addAll(await psdLayers(p, psd, 0));
      await Store.save(p);
      return p;
    });
  }

  Future<void> _action(String action, Project p) async {
    try {
      if (action == 'rename') {
        final name = await askText(context, 'Renomear', p.name);
        if (name == null || name.isEmpty) return;
        p.name = name;
        await Store.save(p);
      } else if (action == 'copy') {
        await Store.duplicate(p);
      } else if (action == 'spck') {
        if (await saveSpck(p)) _say('Arquivo .spck salvo');
      } else if (action == 'delete') {
        final yes = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text('Apagar "${p.name}"?'),
            content: const Text('Não dá para desfazer.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Apagar')),
            ],
          ),
        );
        if (yes != true) return;
        await Store.delete(p);
      }
      await _reload();
    } catch (e) {
      _say('Erro: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _projects;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Spcknimator'),
        actions: [
          IconButton(
              tooltip: 'Configurações',
              onPressed: () => showSettings(context),
              icon: const Icon(Icons.settings)),
          IconButton(
              tooltip: 'Abrir .spck, PSD ou FLA',
              onPressed: _openFile,
              icon: const Icon(Icons.file_open)),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _create,
        icon: const Icon(Icons.add),
        label: const Text('Novo projeto'),
      ),
      body: list == null
          ? const Center(child: CircularProgressIndicator())
          : list.isEmpty
              ? const Center(child: Text('Nenhum projeto ainda. Toque em "Novo projeto".'))
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 240,
                      childAspectRatio: 1.15,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10),
                  itemCount: list.length,
                  itemBuilder: (_, i) => _card(list[i]),
                ),
    );
  }

  Widget _card(Project p) {
    final frame = p.mode == ProjectMode.frame;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(p),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ColoredBox(
                color: frame ? const Color(0xFF3A2A55) : const Color(0xFF16414A),
                child: Icon(frame ? Icons.burst_mode : Icons.timeline, size: 48),
              ),
            ),
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 12),
              title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                  '${frame ? 'Quadro a quadro' : 'Keyframes'} • ${p.width}x${p.height}',
                  maxLines: 1),
              trailing: PopupMenuButton<String>(
                onSelected: (a) => _action(a, p),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rename', child: Text('Renomear')),
                  PopupMenuItem(value: 'copy', child: Text('Duplicar')),
                  PopupMenuItem(value: 'spck', child: Text('Salvar arquivo .spck')),
                  PopupMenuItem(value: 'delete', child: Text('Apagar')),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Configurações do app. Legacy liga o editor igual ao da versão original.
Future<void> showSettings(BuildContext context) => showDialog<void>(
      context: context,
      builder: (d) => ListenableBuilder(
        listenable: AppSettings.instance,
        builder: (_, __) {
          final s = AppSettings.instance;
          return AlertDialog(
            title: const Text('Configurações'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Legacy'),
                  subtitle: Text(s.legacy
                      ? 'Ligado: o editor fica igual ao da versão original.'
                      : 'Desligado: editor Modern (frames, camadas, pivô livre, '
                          'borracha e coordenadas).'),
                  value: s.legacy,
                  onChanged: (v) => s.update(() => s.legacy = v),
                ),
              ],
            ),
            actions: [
              FilledButton(onPressed: () => Navigator.pop(d), child: const Text('Fechar')),
            ],
          );
        },
      ),
    );

/// Mostra "carregando" e bloqueia a tela enquanto a tarefa roda.
Future<T> withBusy<T>(BuildContext context, String text, Future<T> Function() task) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(text),
        content: const LinearProgressIndicator(),
      ),
    ),
  );
  try {
    return await task();
  } finally {
    navigator.pop();
  }
}

Future<String?> askText(BuildContext context, String title, String initial) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(controller: ctl, autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancelar')),
        FilledButton(
            onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('OK')),
      ],
    ),
  );
}

class _NewProject extends StatefulWidget {
  const _NewProject();

  @override
  State<_NewProject> createState() => _NewProjectState();
}

class _NewProjectState extends State<_NewProject> {
  static const sizes = {
    '1280x720 (16:9)': (1280, 720),
    '1920x1080 (16:9)': (1920, 1080),
    '1080x1920 (vertical)': (1080, 1920),
    '1080x1080 (quadrado)': (1080, 1080),
    '512x512 (personagem)': (512, 512),
  };
  final _name = TextEditingController(text: 'Minha animação');
  ProjectMode _mode = ProjectMode.frame;
  String _size = sizes.keys.first;
  int _fps = 24;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Novo projeto'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(controller: _name, decoration: const InputDecoration(labelText: 'Nome')),
            const SizedBox(height: 16),
            SegmentedButton<ProjectMode>(
              segments: const [
                ButtonSegment(value: ProjectMode.frame, label: Text('Quadro')),
                ButtonSegment(value: ProjectMode.keyframe, label: Text('Keyframes')),
              ],
              selected: {_mode},
              onSelectionChanged: (s) => setState(() => _mode = s.first),
            ),
            const SizedBox(height: 8),
            Text(_mode == ProjectMode.frame
                ? 'Você posiciona cada quadro. Sem interpolação.'
                : 'Você marca poses e o app anima o caminho entre elas.'),
            const SizedBox(height: 12),
            DropdownButton<String>(
              isExpanded: true,
              value: _size,
              items: [for (final s in sizes.keys) DropdownMenuItem(value: s, child: Text(s))],
              onChanged: (v) => setState(() => _size = v!),
            ),
            DropdownButton<int>(
              isExpanded: true,
              value: _fps,
              items: [
                for (final f in [8, 12, 24, 30, 60])
                  DropdownMenuItem(value: f, child: Text('$f FPS'))
              ],
              onChanged: (v) => setState(() => _fps = v!),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(
          onPressed: () {
            final (w, h) = sizes[_size]!;
            final name = _name.text.trim();
            Navigator.pop(
              context,
              Project(
                id: newId(),
                name: name.isEmpty ? 'Sem nome' : name,
                mode: _mode,
                width: w,
                height: h,
                fps: _fps,
                length: _fps * 2,
              ),
            );
          },
          child: const Text('Criar'),
        ),
      ],
    );
  }
}
