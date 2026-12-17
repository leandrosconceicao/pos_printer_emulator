import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'escpos.dart';
import 'printer.dart';
import 'printer_face.dart';
import 'receipt_view.dart';
import 'server.dart';
import 'theme.dart';
import 'update.dart';
import 'web_home.dart';

const _configKey = 'printers';
const _tokenKey = 'token';
const _shownKey = 'shownPrinters';
const _themeKey = 'theme';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final shown = [
    for (final port in prefs.getStringList(_shownKey) ?? <String>[])
      ?int.tryParse(port),
  ];
  void saveShown(List<int> ports) =>
      prefs.setStringList(_shownKey, [for (final p in ports) '$p']);
  themeMode.value =
      ThemeMode.values.asNameMap()[prefs.getString(_themeKey)] ??
      ThemeMode.system;
  themeMode.addListener(() => prefs.setString(_themeKey, themeMode.value.name));
  if (kIsWeb) {
    final page = Uri.base;
    // Com `flutter run -d chrome` a página vem do servidor de desenvolvimento,
    // que não tem /ws: passe o servidor com --dart-define=SERVER=...
    const server = String.fromEnvironment('SERVER');
    runApp(
      EmulatorApp(
        WebHome(
          server: server.isNotEmpty
              ? Uri.parse(server)
              : Uri(
                  scheme: page.isScheme('https') ? 'wss' : 'ws',
                  host: page.host,
                  port: page.port,
                  path: '/ws',
                ),
          savedToken: prefs.getString(_tokenKey),
          onLogin: (token) => prefs.setString(_tokenKey, token),
          shown: shown,
          onShownChanged: saveShown,
        ),
      ),
    );
    return;
  }
  late final PrinterHub hub;
  hub = PrinterHub(
    loadPrinters(prefs.getString(_configKey)),
    onConfigChanged: () =>
        prefs.setString(_configKey, jsonEncode(hub.printers)),
  );
  final started = hub.start();
  final update = ValueNotifier<UpdateInfo?>(null);
  Future<void> checkUpdate() async {
    if (update.value != null) return;
    final found = await checkForUpdate();
    if (found == null) return;
    update.value = found;
    // Travada, a aplicação também para de receber comandas.
    await started;
    await hub.stop();
  }

  if (appVersion.isNotEmpty) {
    unawaited(checkUpdate());
    // O emulador costuma ficar aberto por dias.
    Timer.periodic(const Duration(hours: 6), (_) => checkUpdate());
  }
  runApp(
    EmulatorApp(
      ValueListenableBuilder(
        valueListenable: update,
        builder: (context, found, _) => found != null
            ? UpdateRequiredPage(found)
            : HomePage(hub, shown: shown, onShownChanged: saveShown),
      ),
    ),
  );
}

List<Printer> loadPrinters(String? json) {
  if (json != null) {
    try {
      return [
        for (final p in jsonDecode(json) as List)
          Printer.fromJson(p as Map<String, dynamic>),
      ];
    } catch (e) {
      debugPrint('Configuração inválida, usando a padrão: $e');
    }
  }
  return [Printer(name: 'Caixa', port: 9100, paperMm: 80)];
}

class EmulatorApp extends StatelessWidget {
  const EmulatorApp(this.home, {super.key});
  final Widget home;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: themeMode,
    builder: (context, mode, _) => MaterialApp(
      title: 'Emulador de impressora POS',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: mode,
      home: home,
    ),
  );
}

/// Quantas impressoras aparecem lado a lado.
const maxColumns = 3;

class HomePage extends StatefulWidget {
  const HomePage(
    this.hub, {
    super.key,
    this.shown = const [],
    this.onShownChanged,
  });
  final Hub hub;

  /// Portas das impressoras exibidas, da mais antiga para a mais recente.
  final List<int> shown;
  final ValueChanged<List<int>>? onShownChanged;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Hub get hub => widget.hub;

  /// Portas das impressoras marcadas, da mais antiga para a mais recente.
  /// Pode conter portas de impressoras removidas, ignoradas em [_visible].
  late List<int> _shown = [...widget.shown];

  bool get _narrow => MediaQuery.sizeOf(context).width < 700;

  /// Comandas já mostradas: só as que chegam depois saem da fenda animadas.
  final Set<String> _seen = {};

  /// Impressoras cujas comandas já foram mostradas ao menos uma vez.
  final Set<int> _known = {};

  /// Impressoras na tela: as marcadas que existem, ou a primeira cadastrada.
  /// Na tela estreita, só a última marcada.
  List<Printer> _visible() {
    final marked = [
      for (final port in _shown)
        ?hub.printers.where((p) => p.port == port).firstOrNull,
    ];
    if (marked.isEmpty) marked.addAll(hub.printers.take(1));
    return _narrow && marked.isNotEmpty ? [marked.last] : marked;
  }

  void _setShown(List<int> ports) {
    final existing = {for (final p in hub.printers) p.port};
    setState(() => _shown = ports.where(existing.contains).toList());
    widget.onShownChanged?.call(_shown);
  }

  /// Marca ou desmarca. A quarta tira a mais antiga e a última não sai.
  void _toggle(Printer printer) {
    if (_narrow) return _setShown([printer.port]);
    final visible = [for (final p in _visible()) p.port];
    if (visible.contains(printer.port)) {
      if (visible.length > 1) _setShown(visible..remove(printer.port));
      return;
    }
    visible.add(printer.port);
    _setShown(visible.sublist(max(0, visible.length - maxColumns)));
  }

  Future<void> _edit([Printer? printer]) async {
    final result = await showDialog<Printer>(
      context: context,
      builder: (_) => PrinterDialog(hub, printer),
    );
    if (result == null) return;
    if (printer == null) {
      await hub.add(result);
      if (mounted) _toggle(result);
    } else {
      final oldPort = printer.port;
      await hub.update(
        printer,
        name: result.name,
        port: result.port,
        paperMm: result.paperMm,
      );
      if (mounted) {
        _setShown([
          for (final port in _shown) port == oldPort ? result.port : port,
        ]);
      }
    }
  }

  Future<void> _remove(Printer printer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remover ${printer.name}?'),
        content: const Text('As comandas recebidas por ela serão perdidas.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remover'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await hub.remove(printer);
  }

  Future<void> _typeText(Printer printer) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => const TextDialog(),
    );
    if (text != null) hub.submit(printer, encodeText(text));
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: hub.changes,
    builder: (context, _) {
      final visible = _visible();
      final content = ColoredBox(
        color: PrinterColors.of(context).bench,
        child: visible.isEmpty
            ? const Center(child: Text('Adicione uma impressora.'))
            : Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                // Uma escala só para todas as colunas: a bobina de 58 mm
                // continua mais estreita que a de 80 mm.
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    const gap = 12.0, sides = 2 * 28.0;
                    final column =
                        (constraints.maxWidth - gap * (visible.length - 1)) /
                        visible.length;
                    final widest = visible
                        .map((p) => paperWidth(p.dots))
                        .reduce(max);
                    final scale = min(1.0, (column - sides) / widest);
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: gap,
                      children: [
                        for (final printer in visible)
                          Expanded(child: _receipts(printer, scale)),
                      ],
                    );
                  },
                ),
              ),
      );
      if (_narrow) {
        return Scaffold(
          appBar: AppBar(title: const Text('Emulador POS')),
          drawer: Drawer(child: SafeArea(child: _sidebar(visible))),
          body: content,
        );
      }
      return Scaffold(
        body: Row(
          children: [
            SizedBox(width: 300, child: _sidebar(visible)),
            const VerticalDivider(width: 1),
            Expanded(child: content),
          ],
        ),
      );
    },
  );

  Widget _sidebar(List<Printer> visible) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Text(
              'Impressoras',
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                for (final p in hub.printers)
                  ListTile(
                    selected: visible.contains(p),
                    selectedTileColor: colors.secondaryContainer,
                    leading: Checkbox(
                      value: visible.contains(p),
                      semanticLabel: 'Mostrar ${p.name}',
                      onChanged: (_) => _tapPrinter(p),
                    ),
                    title: Text(p.name),
                    subtitle: Text.rich(
                      TextSpan(
                        text: 'Porta ${p.port}, ${p.paperMm}\u00a0mm',
                        children: [
                          if (p.error != null)
                            TextSpan(
                              text: '\n${p.error}',
                              style: TextStyle(color: colors.error),
                            ),
                        ],
                      ),
                    ),
                    onTap: () => _tapPrinter(p),
                    trailing: PopupMenuButton<void Function()>(
                      tooltip: 'Opções de ${p.name}',
                      onSelected: (action) => action(),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: () => _edit(p),
                          child: const ListTile(
                            leading: Icon(Icons.edit_outlined),
                            title: Text('Editar'),
                          ),
                        ),
                        PopupMenuItem(
                          value: () => _remove(p),
                          child: const ListTile(
                            leading: Icon(Icons.delete_outline),
                            title: Text('Remover'),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!_narrow) ...[
                  Text(
                    'Marque até $maxColumns impressoras para ver lado a lado.',
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                ],
                FilledButton.icon(
                  onPressed: _edit,
                  icon: const Icon(Icons.add),
                  label: const Text('Adicionar impressora'),
                ),
                const SizedBox(height: 16),
                ValueListenableBuilder(
                  valueListenable: themeMode,
                  builder: (context, mode, _) => SegmentedButton<ThemeMode>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.system,
                        icon: Icon(Icons.brightness_auto_outlined),
                        tooltip: 'Tema do sistema',
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: Icon(Icons.light_mode_outlined),
                        tooltip: 'Tema claro',
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: Icon(Icons.dark_mode_outlined),
                        tooltip: 'Tema escuro',
                      ),
                    ],
                    selected: {mode},
                    onSelectionChanged: (s) => themeMode.value = s.single,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  hub.error ?? 'API HTTP na porta ${hub.httpPort}',
                  style: TextStyle(
                    color: hub.error == null
                        ? colors.onSurfaceVariant
                        : colors.error,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _tapPrinter(Printer printer) {
    _toggle(printer);
    // No celular a lista fica no menu: fecha para mostrar a escolhida.
    if (_narrow) Navigator.of(context).maybePop();
  }

  Widget _receipts(Printer printer, double scale) {
    final entries = [
      for (final job in printer.jobs.reversed)
        for (final (i, receipt) in job.receipts.indexed.toList().reversed)
          (
            '${printer.port}/${job.time.microsecondsSinceEpoch}/$i',
            job.time,
            receipt,
          ),
    ];
    // Ao abrir, ou ao marcar a impressora, o que já existe aparece parado.
    // Marca tudo agora, senão as comandas fora da tela animariam ao rolar.
    final firstTime = _known.add(printer.port);
    final arrived = {
      for (final (key, _, _) in entries)
        if (_seen.add(key) && !firstTime) key,
    };
    final colors = PrinterColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
          child: PrinterFace(
            printer,
            onClear: entries.isEmpty ? null : () => hub.clear(printer),
            onType: () => _typeText(printer),
            slotWidth: paperWidth(printer.dots) * scale,
          ),
        ),
        Expanded(
          child: entries.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Nenhuma comanda ainda.\n${hub.howToSend(printer)}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              // O papel fica logo abaixo da fenda, sem espaço no topo.
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: entries.length,
                  itemBuilder: (_, i) {
                    final (key, time, receipt) = entries[i];
                    return _entry(
                      key,
                      time,
                      receipt,
                      arrived.contains(key),
                      colors,
                      scale,
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _entry(
    String key,
    DateTime time,
    Receipt receipt,
    bool animate,
    PrinterColors colors,
    double scale,
  ) {
    final size = receiptSize(receipt) * scale;
    final theme = Theme.of(context);
    final muted = TextStyle(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Padding(
      key: ValueKey(key),
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        children: [
          FeedIn(
            animate: animate,
            paperDots: receipt.height,
            child: SizedBox.fromSize(
              size: size,
              child: FittedBox(
                child: ReceiptView(receipt, paper: colors.paper),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            [
              time.hour,
              time.minute,
              time.second,
            ].map((n) => '$n'.padLeft(2, '0')).join(':'),
            style: theme.textTheme.bodySmall?.merge(muted),
          ),
          for (final warning in receipt.warnings)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 18,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      warning,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Devolve uma [Printer] com os valores digitados, ou nulo se cancelado.
class PrinterDialog extends StatefulWidget {
  const PrinterDialog(this.hub, this.printer, {super.key});
  final Hub hub;
  final Printer? printer;

  @override
  State<PrinterDialog> createState() => _PrinterDialogState();
}

class _PrinterDialogState extends State<PrinterDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.printer?.name);
  late final _port = TextEditingController(
    text: '${widget.printer?.port ?? _freePort()}',
  );
  late int _paperMm = widget.printer?.paperMm ?? 80;

  int _freePort() {
    var port = 9100;
    while (widget.hub.printers.any((p) => p.port == port)) {
      port++;
    }
    return port;
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(
      context,
      Printer(
        name: _name.text.trim(),
        port: int.parse(_port.text),
        paperMm: _paperMm,
      ),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.printer == null ? 'Nova impressora' : 'Editar'),
    content: Form(
      key: _form,
      child: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Nome'),
              validator: (v) =>
                  v == null || v.trim().isEmpty ? 'Informe um nome' : null,
              onFieldSubmitted: (_) => _save(),
            ),
            TextFormField(
              controller: _port,
              decoration: const InputDecoration(labelText: 'Porta TCP'),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              validator: (v) => widget.hub.validatePort(
                int.tryParse(v ?? ''),
                widget.printer,
              ),
              onFieldSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 24),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 58, label: Text('58 mm')),
                ButtonSegment(value: 80, label: Text('80 mm')),
              ],
              selected: {_paperMm},
              onSelectionChanged: (s) => setState(() => _paperMm = s.single),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(onPressed: _save, child: const Text('Salvar')),
    ],
  );
}

class TextDialog extends StatefulWidget {
  const TextDialog({super.key});

  @override
  State<TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<TextDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Digitar texto'),
    content: SizedBox(
      width: 520,
      child: TextField(
        controller: _text,
        autofocus: true,
        minLines: 12,
        maxLines: 12,
        style: const TextStyle(fontFamily: 'ReceiptMono', fontSize: 14),
        decoration: const InputDecoration(
          border: OutlineInputBorder(),
          labelText: 'Conteúdo da comanda',
          alignLabelWithHint: true,
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _text.text),
        child: const Text('Imprimir'),
      ),
    ],
  );
}
