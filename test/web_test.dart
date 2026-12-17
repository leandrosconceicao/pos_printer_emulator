import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pos_printer_emulator/escpos.dart';
import 'package:pos_printer_emulator/printer.dart';
import 'package:pos_printer_emulator/remote.dart';
import 'package:pos_printer_emulator/server.dart';

const token = '0123456789abcdef';

void main() {
  late PrinterHub hub;
  late Directory web;
  late List<RemoteHub> pages;
  var saves = 0;

  Future<int> freePort() async {
    final s = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    final port = s.port;
    await s.close();
    return port;
  }

  setUp(() async {
    web = Directory.systemTemp.createTempSync('pos_web');
    File('${web.path}/index.html').writeAsStringSync('pagina');
    File('${web.path}/app.js').writeAsStringSync('js');
    saves = 0;
    pages = [];
    hub = PrinterHub(
      [Printer(name: 'Caixa', port: await freePort(), paperMm: 80)],
      httpPort: await freePort(),
      token: token,
      webRoot: web,
      tcpAddress: '127.0.0.1',
      onConfigChanged: () => saves++,
    );
    await hub.start();
  });
  tearDown(() async {
    for (final p in pages) {
      p.close();
    }
    await hub.stop();
    web.deleteSync(recursive: true);
  });

  Future<(int, String, HttpHeaders)> send(
    String method,
    String path, {
    String? auth,
  }) async {
    final client = HttpClient();
    final r = await client.open(method, '127.0.0.1', hub.httpPort, path);
    r.headers.set('content-type', 'text/plain');
    if (auth != null) r.headers.set('authorization', auth);
    if (method == 'POST') r.write('oi');
    final response = await r.close();
    final body = await utf8.decodeStream(response);
    client.close();
    return (response.statusCode, body, response.headers);
  }

  Future<void> until(bool Function() ready) async {
    for (var i = 0; i < 500 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ready(), isTrue);
  }

  RemoteHub open([String t = token]) {
    final page = RemoteHub(Uri.parse('ws://127.0.0.1:${hub.httpPort}/ws'), t);
    pages.add(page);
    return page;
  }

  test('POST só é aceito com o token', () async {
    final path = '/print/${hub.printers.single.port}';
    for (final auth in [null, 'Bearer errado', 'Bearer ${token}x', token]) {
      expect((await send('POST', path, auth: auth)).$1, 401);
    }
    // Sem token não revela quais impressoras existem.
    expect((await send('POST', '/print/1')).$1, 401);
    expect(hub.printers.single.jobs, isEmpty);
    expect((await send('POST', path, auth: 'Bearer $token')).$1, 200);
    expect(hub.printers.single.jobs, hasLength(1));
  });

  test('PDV no navegador pode enviar (CORS)', () async {
    final (code, _, headers) = await send('OPTIONS', '/print/9100');
    expect(code, 204);
    expect(headers.value('access-control-allow-origin'), '*');
    expect(
      headers.value('access-control-allow-headers'),
      contains('authorization'),
    );
  });

  test('serve a página e nada fora da pasta', () async {
    expect((await send('GET', '/')).$2, 'pagina');
    expect(
      (await send('GET', '/app.js')).$3.contentType?.mimeType,
      'text/javascript',
    );
    for (final path in ['/%2e%2e/%2e%2e/etc/passwd', '/..%2fpubspec.yaml']) {
      expect((await send('GET', path)).$1, 401);
    }
  });

  test('página com token errado é recusada e não recebe nada', () async {
    final page = open('token-errado-123');
    await until(() => page.rejected);
    hub.submit(hub.printers.single, encodeText('segredo'));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(page.printers, isEmpty);
  });

  test('comando antes do login é recusado', () async {
    final ws = await WebSocket.connect('ws://127.0.0.1:${hub.httpPort}/ws');
    ws.add(
      jsonEncode({'action': 'remove', 'target': hub.printers.single.port}),
    );
    await ws.drain<void>();
    expect(ws.closeCode, wsUnauthorized);
    expect(hub.printers, hasLength(1));
  });

  test('páginas recebem histórico e comandas novas ao vivo', () async {
    hub.submit(hub.printers.single, encodeText('antiga'));
    final a = open(), b = open();
    await until(() => a.ready && b.ready);
    expect(a.printers.single.jobs.single.receipts.single.text, 'antiga\n');
    a.submit(a.printers.single, encodeText('Pão'));
    await until(() => [a, b].every((p) => p.printers.single.jobs.length == 2));
    expect(b.printers.single.jobs.last.receipts.single.text, 'Pão\n');
    a.clear(a.printers.single);
    await until(() => b.printers.single.jobs.isEmpty);
  });

  test('página cadastra, edita e remove; servidor recusa inválidas', () async {
    final page = open();
    await until(() => page.ready);
    final port = await freePort();
    await page.add(Printer(name: 'Bar', port: port, paperMm: 58));
    await until(() => page.printers.length == 2);
    expect(page.printers.last.online, isTrue);
    expect(saves, 1);

    await page.add(Printer(name: 'Repetida', port: port, paperMm: 58));
    await page.add(Printer(name: 'Baixa', port: 80, paperMm: 58));
    await page.add(Printer(name: 'Larga', port: await freePort(), paperMm: 99));
    final bar = page.printers.last;
    await page.update(bar, name: 'Copa', port: port, paperMm: 80);
    await until(() => page.printers.last.name == 'Copa');
    expect(hub.printers, hasLength(2));
    expect(hub.printers.last.paperMm, 80);

    await page.remove(page.printers.last);
    await until(() => page.printers.length == 1);
    expect(saves, 3);
  });

  test('reconecta e envia o que foi feito sem conexão', () async {
    final page = open();
    await until(() => page.ready);
    await hub.stop();
    await until(() => page.error != null);
    page.submit(page.printers.single, encodeText('offline'));
    await hub.start();
    await until(() => page.error == null);
    await until(() => page.printers.single.jobs.isNotEmpty);
  });
}
