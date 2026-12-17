import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pos_printer_emulator/printer.dart';
import 'package:pos_printer_emulator/server.dart';

Future<int> freePort() async {
  final s = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
  final port = s.port;
  await s.close();
  return port;
}

void main() {
  late PrinterHub hub;
  late Printer wide, narrow;

  setUp(() async {
    wide = Printer(name: 'Caixa', port: await freePort(), paperMm: 80);
    narrow = Printer(name: 'Bar', port: await freePort(), paperMm: 58);
    hub = PrinterHub(
      [wide, narrow],
      httpPort: await freePort(),
      idle: const Duration(milliseconds: 150),
      maxBytes: 1000,
    );
    await hub.start();
  });
  tearDown(() => hub.stop());

  Future<void> until(bool Function() ready) async {
    for (var i = 0; i < 200 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ready(), isTrue);
  }

  Future<Socket> connect(Printer p) => Socket.connect('127.0.0.1', p.port);

  test(
    'duas impressoras recebem ao mesmo tempo, cada uma na sua largura',
    () async {
      await Future.wait([
        for (final p in [wide, narrow])
          connect(p).then((s) async {
            s.write('x' * 40);
            await s.close();
          }),
      ]);
      await until(() => wide.jobs.isNotEmpty && narrow.jobs.isNotEmpty);
      expect(wide.jobs.single.receipts.single.text, '${'x' * 40}\n');
      expect(
        narrow.jobs.single.receipts.single.text,
        '${'x' * 32}\n${'x' * 8}\n',
      );
    },
  );

  test(
    'comando dividido em pacotes, conexão aberta e fim por inatividade',
    () async {
      final s = await connect(wide);
      s.add([...'A\n'.codeUnits, 0x1D]);
      await s.flush();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      s.add([0x56, 0x00, ...'B\n'.codeUnits]);
      await until(() => wide.jobs.isNotEmpty);
      expect(wide.jobs.single.receipts.map((r) => r.text), ['A\n', 'B\n']);
      s.write('C\n');
      await until(() => wide.jobs.length == 2);
      s.destroy();
    },
  );

  test('responde status sem criar comanda', () async {
    final s = await connect(wide);
    final replies = <int>[];
    s.listen(replies.addAll);
    s.add([0x10, 0x04]);
    await s.flush();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    s.add([0x01, 0x1D, 0x72, 0x01]);
    await until(() => replies.length == 2);
    expect(replies, [0x12, 0x00]);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(wide.jobs, isEmpty);
    s.destroy();
  });

  test('porta ocupada gera erro só naquela impressora', () async {
    final busy = Printer(name: 'Dup', port: hub.httpPort, paperMm: 80);
    await hub.add(busy);
    expect(busy.online, isFalse);
    expect(busy.error, contains('indisponível'));
    expect(wide.online, isTrue);
    await hub.update(busy, name: 'Dup', port: await freePort(), paperMm: 80);
    expect([busy.online, busy.error], [true, null]);
  });

  test('trabalho acima do limite é descartado', () async {
    final s = await connect(wide);
    s.done.catchError((_) {});
    s.listen((_) {}, onError: (_) {});
    s.write('x' * 2000);
    await until(() => wide.error != null);
    expect(wide.jobs, isEmpty);
    s.destroy();
  });

  test('API HTTP', () async {
    Future<int> post(Object port, String? type, String body) async {
      final client = HttpClient();
      final r = await client.post('127.0.0.1', hub.httpPort, '/print/$port');
      if (type != null) r.headers.set('content-type', type);
      r.add(utf8.encode(body));
      final code = (await r.close()).statusCode;
      client.close();
      return code;
    }

    expect(await post(wide.port, 'text/plain', 'Café'), 200);
    expect(wide.jobs.single.receipts.single.text, 'Café\n');
    expect(
      await post(wide.port, 'application/octet-stream', '\x1ba\x01oi'),
      200,
    );
    expect(wide.jobs.last.receipts.single.text, 'oi\n');
    expect(await post(1, 'text/plain', 'x'), 404);
    expect(await post(wide.port, null, 'x'), 415);
    expect(await post(wide.port, 'text/plain', 'x' * 2000), 413);
    expect(wide.jobs, hasLength(2));
  });

  test('guarda as últimas 200 comandas', () {
    for (var i = 0; i < 205; i++) {
      hub.submit(wide, utf8.encode('$i'));
    }
    expect(wide.jobs, hasLength(200));
    expect(wide.jobs.first.receipts.single.text, '5\n');
  });
}
