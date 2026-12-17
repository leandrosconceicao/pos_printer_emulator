import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pos_printer_emulator/update.dart';

void main() {
  test('compara versões', () {
    expect(isNewer('v1.2.0', '1.1.9'), isTrue);
    expect(isNewer('v1.10.0', '1.9.0'), isTrue);
    expect(isNewer('v2.0.0', '1.99.99'), isTrue);
    expect(isNewer('v1.2.0', '1.2.0'), isFalse);
    expect(isNewer('v1.1.0', '1.2.0'), isFalse);
    // Formato desconhecido nunca trava o app.
    expect(isNewer('v1.3.0-beta', '1.2.0'), isFalse);
    expect(isNewer('nightly', '1.2.0'), isFalse);
    expect(isNewer('v1.3.0', 'dev'), isFalse);
  });

  group('consulta ao GitHub', () {
    late HttpServer server;
    late int port;
    var status = 200;
    var tag = 'v1.3.0';

    setUp(() async {
      status = 200;
      tag = 'v1.3.0';
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      server.listen((request) {
        request.response.statusCode = status;
        if (status == 200) {
          request.response.write(
            jsonEncode({
              'tag_name': tag,
              'html_url': 'https://github.com/dono/repo/releases/tag/$tag',
            }),
          );
        }
        request.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    Future<UpdateInfo?> check({String current = '1.2.0'}) => checkForUpdate(
      current: current,
      repository: 'dono/repo',
      api: Uri.parse('http://127.0.0.1:$port/latest'),
    );

    test('encontra a versão nova', () async {
      final found = await check();
      expect(found?.version, '1.3.0');
      expect(found?.url, endsWith('/tag/v1.3.0'));
    });

    test('já na última versão', () async {
      expect(await check(current: '1.3.0'), isNull);
    });

    test('sem versões publicadas ou com erro não trava', () async {
      status = 404;
      expect(await check(), isNull);
      status = 500;
      expect(await check(), isNull);
    });

    test('sem conexão não trava', () async {
      await server.close(force: true);
      expect(await check(), isNull);
    });

    test('fora do pipeline não consulta', () async {
      expect(await check(current: ''), isNull);
    });
  });
}
