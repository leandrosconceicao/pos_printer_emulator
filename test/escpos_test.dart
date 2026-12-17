import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pos_printer_emulator/escpos.dart';

List<Receipt> parse(List<Object> parts, [int width = 576]) {
  final out = BytesBuilder();
  for (final p in parts) {
    p is String ? out.add(latin1.encode(p)) : out.addByte(p as int);
  }
  return parseEscPos(out.takeBytes(), width);
}

List<CharItem> chars(Receipt r) => r.items.whereType<CharItem>().toList();
BitmapItem bitmap(Receipt r) => r.items.whereType<BitmapItem>().single;

void main() {
  test('quebra em 48 e 32 colunas na fonte A e 42 na fonte B', () {
    expect(parse(['x' * 49]).single.text, '${'x' * 48}\nx\n');
    expect(parse(['x' * 33], 384).single.text, '${'x' * 32}\nx\n');
    expect(
      parse(['\x1bM\x01${'x' * 43}'], 384).single.text,
      '${'x' * 42}\nx\n',
    );
  });

  test('acentos nas tabelas usadas no Brasil', () {
    expect(parse(['\x1bt\x02', 0x87, 0xC6]).single.text, 'çã\n');
    expect(parse(['\x1bt\x03', 0x84]).single.text, 'ã\n');
    expect(parse(['\x1bt\x13', 0xD5]).single.text, '€\n');
    final typed = parseEscPos(encodeText('Pão é R\$ 5 日\x1b@'), 576).single;
    expect(typed.text, 'Pão é R\$ 5 ?@\n');
  });

  test('estilos, tamanho e alinhamento', () {
    final r = parse(['\x1ba\x01\x1bE\x01\x1d!\x11AB\n\x1b@C']).single;
    final [a, b, c] = chars(r);
    expect([a.width, a.height, a.bold], [24, 48, true]);
    expect([a.x, b.x], [264, 288]);
    expect([c.x, c.y, c.width, c.bold], [0, 48, 12, false]);
  });

  test('tabulação e posição absoluta', () {
    final r = parse(['A\tB\x1b\$', 0x2C, 0x01, 'C']).single;
    expect(chars(r).map((c) => c.x), [0, 96, 300]);
  });

  test('ESC d conta a linha pendente', () {
    expect(parse(['A\x1bd\x03B']).single.text, 'A\n\n\nB\n');
  });

  test('corte separa comandas e não cria comanda vazia', () {
    final r = parse(['um\n\x1dV\x00dois\n\x1dVB\x00\n\n\x1b@']);
    expect(r.map((e) => e.text), ['um\n', 'dois\n']);
    expect(chars(r[1]).first.y, 0);
  });

  test('QR Code', () {
    const data = 'https://exemplo.com';
    final r = parse([
      '\x1d(k\x03\x001C\x04',
      '\x1d(k',
      data.length + 3,
      0,
      '1P0$data',
      '\x1d(k\x03\x001Q0',
    ]).single;
    final qr = bitmap(r);
    expect(qr.columns, 25);
    expect([qr.width, qr.height], [100, 100]);
    expect(r.warnings, isEmpty);
    // Padrão localizador no canto: 7 módulos pretos e 1 branco.
    expect(
      [for (var c = 0; c < 8; c++) qr.isBlack(c, 0)],
      [true, true, true, true, true, true, true, false],
    );
  });

  test('código de barras nas duas formas, com texto', () {
    final a = parse(['\x1dH\x02\x1dh\x50\x1dk\x02789100031550', 0]).single;
    expect(
      [bitmap(a).columns, bitmap(a).width, bitmap(a).height],
      [95, 285, 80],
    );
    expect(a.text, '789100031550\n');
    final b = parse(['\x1dH\x02\x1dk\x49\x06{C', 12, 34, 56, 78]).single;
    expect(b.text, '12345678\n');
    expect(bitmap(b).columns, 11 * 6 + 13);
  });

  test('código inválido ou largo demais vira aviso', () {
    expect(parse(['\x1dk\x02abc', 0]).single.warnings, hasLength(1));
    final wide = parse(['\x1dw\x06\x1dk\x45\x14${'A' * 20}']).single;
    expect(wide.items, isEmpty);
    expect(wide.warnings.single, contains('não impresso'));
  });

  test('imagens GS v 0, ESC * e GS ( L', () {
    final v = bitmap(parse(['\x1dv0\x00\x01\x00\x02\x00', 0x80, 0x01]).single);
    expect([v.width, v.height], [8, 2]);
    expect(
      [v.isBlack(0, 0), v.isBlack(7, 1), v.isBlack(1, 0)],
      [true, true, false],
    );

    final c = bitmap(
      parse(['\x1b*\x21\x02\x00', 0x80, 0, 0, 0, 0, 0x01]).single,
    );
    expect([c.width, c.height], [2, 24]);
    expect(
      [c.isBlack(0, 0), c.isBlack(1, 23), c.isBlack(1, 0)],
      [true, true, false],
    );

    final g = parse([
      '\x1d(L\x0b\x000p0\x01\x011\x08\x00\x01\x00',
      0xF0,
      '\x1d(L\x02\x0002',
    ]).single;
    expect([bitmap(g).isBlack(3, 0), bitmap(g).isBlack(4, 0)], [true, false]);
  });

  test('comando não suportado é avisado sem sujar o texto', () {
    final r = parse(['\x1cp\x01\x00ok']).single;
    expect(r.text, 'ok\n');
    expect(r.warnings.single, contains('FS p'));
  });

  test('dados truncados ou aleatórios nunca lançam erro', () {
    final ok = latin1.encode('oi\x1dv0\x00\x10\x00\x10\x00abc');
    expect(parseEscPos(ok, 576).single.text, 'oi\n');
    final random = Random(1);
    const lead = [0x1B, 0x1D, 0x1C, 0x10];
    for (var i = 0; i < 5000; i++) {
      final bytes = [
        for (var j = 0; j < 60; j++)
          random.nextInt(4) == 0
              ? lead[random.nextInt(4)]
              : random.nextInt(256),
      ];
      parseEscPos(Uint8List.fromList(bytes), 384);
    }
  });
}
