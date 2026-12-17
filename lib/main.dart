import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'escpos.dart';
import 'printer.dart';
import 'receipt_view.dart';
import 'server.dart';
import 'web_home.dart';

const _configKey = 'printers';
const _tokenKey = 'token';
const _shownKey = 'shownPrinters';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final shown = [
    for (final port in prefs.getStringList(_shownKey) ?? <String>[])
      ?int.tryParse(port),
  ];
  void saveShown(List<int> ports) =>
      prefs.setStringList(_shownKey, [for (final p in ports) '$p']);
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
  unawaited(hub.start());
  runApp(EmulatorApp(HomePage(hub, shown: shown, onShownChanged: saveShown)));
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
  Widget build(BuildContext context) => MaterialApp(
    title: 'Emulador de impressora POS',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: const Color(0xFF2F5D62)),
    home: home,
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
      final content = visible.isEmpty
          ? const Center(child: Text('Adicione uma impressora.'))
          : Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, printer) in visible.indexed) ...[
                  if (i > 0) const VerticalDivider(width: 1),
                  Expanded(child: _receipts(printer)),
                ],
              ],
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
        children: [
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
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Editar ${p.name}',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => _edit(p),
                        ),
                        IconButton(
                          tooltip: 'Remover ${p.name}',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _remove(p),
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

  Widget _receipts(Printer printer) {
    final entries = [
      for (final job in printer.jobs.reversed)
        for (final receipt in job.receipts.reversed) (job.time, receipt),
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          // Colunas estreitas mostram só os ícones, para os cabeçalhos terem
          // a mesma altura e as comandas começarem alinhadas.
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 440;
              final clear = entries.isEmpty ? null : () => hub.clear(printer);
              void type() => _typeText(printer);
              return Row(
                children: [
                  Expanded(
                    child: Text(
                      printer.name,
                      style: Theme.of(context).textTheme.titleLarge,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (compact) ...[
                    IconButton(
                      tooltip: 'Limpar',
                      onPressed: clear,
                      icon: const Icon(Icons.clear_all),
                    ),
                    IconButton.filledTonal(
                      tooltip: 'Digitar texto',
                      onPressed: type,
                      icon: const Icon(Icons.keyboard),
                    ),
                  ] else ...[
                    TextButton.icon(
                      onPressed: clear,
                      icon: const Icon(Icons.clear_all),
                      label: const Text('Limpar'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: type,
                      icon: const Icon(Icons.keyboard),
                      label: const Text('Digitar texto'),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
        Expanded(
          child: ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: entries.isEmpty
                ? Center(
                    child: Text(
                      'Nenhuma comanda. ${hub.howToSend(printer)}',
                      textAlign: TextAlign.center,
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(24),
                    itemCount: entries.length,
                    itemBuilder: (_, i) => _entry(entries[i].$1, entries[i].$2),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _entry(DateTime time, Receipt receipt) => Padding(
    key: ObjectKey(receipt),
    padding: const EdgeInsets.only(bottom: 32),
    child: Column(
      children: [
        Text(
          [
            time.hour,
            time.minute,
            time.second,
          ].map((n) => '$n'.padLeft(2, '0')).join(':'),
        ),
        const SizedBox(height: 8),
        FittedBox(fit: BoxFit.scaleDown, child: ReceiptView(receipt)),
        for (final warning in receipt.warnings)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              warning,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    ),
  );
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
