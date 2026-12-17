import 'dart:async';
import 'dart:convert';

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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  if (kIsWeb) {
    final page = Uri.base;
    runApp(
      EmulatorApp(
        WebHome(
          server: Uri(
            scheme: page.isScheme('https') ? 'wss' : 'ws',
            host: page.host,
            port: page.port,
            path: '/ws',
          ),
          savedToken: prefs.getString(_tokenKey),
          onLogin: (token) => prefs.setString(_tokenKey, token),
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
  runApp(EmulatorApp(HomePage(hub)));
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

class HomePage extends StatefulWidget {
  const HomePage(this.hub, {super.key});
  final Hub hub;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Hub get hub => widget.hub;

  /// Porta da impressora selecionada.
  int? _selected;

  Future<void> _edit([Printer? printer]) async {
    final result = await showDialog<Printer>(
      context: context,
      builder: (_) => PrinterDialog(hub, printer),
    );
    if (result == null) return;
    if (printer == null) {
      await hub.add(result);
      if (mounted) setState(() => _selected = result.port);
    } else {
      await hub.update(
        printer,
        name: result.name,
        port: result.port,
        paperMm: result.paperMm,
      );
      if (mounted) setState(() => _selected = result.port);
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
      final selected =
          hub.printers.where((p) => p.port == _selected).firstOrNull ??
          hub.printers.firstOrNull;
      final content = selected == null
          ? const Center(child: Text('Adicione uma impressora.'))
          : _receipts(selected);
      if (MediaQuery.sizeOf(context).width < 700) {
        return Scaffold(
          appBar: AppBar(title: const Text('Emulador POS')),
          drawer: Drawer(child: SafeArea(child: _sidebar(selected))),
          body: content,
        );
      }
      return Scaffold(
        body: Row(
          children: [
            SizedBox(width: 300, child: _sidebar(selected)),
            const VerticalDivider(width: 1),
            Expanded(child: content),
          ],
        ),
      );
    },
  );

  Widget _sidebar(Printer? selected) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      child: Column(
        children: [
          Expanded(
            child: ListView(
              children: [
                for (final p in hub.printers)
                  ListTile(
                    selected: p == selected,
                    selectedTileColor: colors.secondaryContainer,
                    leading: Icon(
                      p.online ? Icons.print : Icons.print_disabled,
                      color: p.online ? null : colors.error,
                      semanticLabel: p.online ? 'Online' : 'Offline',
                    ),
                    title: Text(p.name),
                    subtitle: Text.rich(
                      TextSpan(
                        text: 'Porta ${p.port}, ${p.paperMm} mm',
                        children: [
                          if (p.error != null)
                            TextSpan(
                              text: '\n${p.error}',
                              style: TextStyle(color: colors.error),
                            ),
                        ],
                      ),
                    ),
                    onTap: () => setState(() => _selected = p.port),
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

  Widget _receipts(Printer printer) {
    final entries = [
      for (final job in printer.jobs.reversed)
        for (final receipt in job.receipts.reversed) (job.time, receipt),
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 8,
              children: [
                Text(
                  printer.name,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: entries.isEmpty
                          ? null
                          : () => hub.clear(printer),
                      icon: const Icon(Icons.clear_all),
                      label: const Text('Limpar'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => _typeText(printer),
                      icon: const Icon(Icons.keyboard),
                      label: const Text('Digitar texto'),
                    ),
                  ],
                ),
              ],
            ),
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
