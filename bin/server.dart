import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:pos_printer_emulator/printer.dart';
import 'package:pos_printer_emulator/server.dart';

/// Servidor da versão web. Uso: dart run bin/server.dart [configuração.json]
Future<void> main(List<String> args) async {
  final file = File(args.firstOrNull ?? 'pos_printer.json');
  if (!file.existsSync()) {
    final random = Random.secure();
    file.createSync(recursive: true);
    // Antes de gravar o token. No Windows vale a permissão da pasta.
    if (!Platform.isWindows) Process.runSync('chmod', ['600', file.path]);
    _write(file, {
      'token': [
        for (var i = 0; i < 16; i++)
          random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join(),
      'httpPort': 8080,
      'tcpAddress': '127.0.0.1',
      'printers': [Printer(name: 'Caixa', port: 9100, paperMm: 80)],
    });
  }

  final config = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final token = config['token'] as String;
  if (token.length < 16) {
    stderr.writeln(
      'O token em ${file.path} precisa de ao menos 16 caracteres.',
    );
    exit(1);
  }
  final webRoot = Directory('build/web');
  final printers = [
    for (final p in config['printers'] as List)
      Printer.fromJson(p as Map<String, dynamic>),
  ];
  final hub = PrinterHub(
    printers,
    httpPort: config['httpPort'] as int,
    tcpAddress: config['tcpAddress'] as String,
    token: token,
    webRoot: webRoot,
    onConfigChanged: () => _write(file, {...config, 'printers': printers}),
  );
  await hub.start();
  if (hub.error != null) {
    stderr.writeln(hub.error);
    exit(1);
  }
  stdout
    ..writeln('Página e API: http://localhost:${hub.httpPort}')
    ..writeln('Token: $token');
  for (final p in printers.where((p) => p.error != null)) {
    stderr.writeln('${p.name}: ${p.error}');
  }
  if (!File('${webRoot.path}/index.html').existsSync()) {
    stderr.writeln(
      'Página não compilada. Rode: flutter build web --no-web-resources-cdn',
    );
  }
}

void _write(File file, Map<String, dynamic> config) => file.writeAsStringSync(
  const JsonEncoder.withIndent('  ').convert(config),
  flush: true,
);
