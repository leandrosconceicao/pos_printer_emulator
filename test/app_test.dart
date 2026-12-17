import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_printer_emulator/escpos.dart';
import 'package:pos_printer_emulator/main.dart';
import 'package:pos_printer_emulator/printer.dart';
import 'package:pos_printer_emulator/receipt_view.dart';
import 'package:pos_printer_emulator/server.dart';
import 'package:pos_printer_emulator/theme.dart';
import 'package:pos_printer_emulator/update.dart';

/// Comanda com todos os recursos desenháveis.
final sample = [
  ...latin1.encode('\x1b@\x1bt\x10\x1ba\x01\x1d!\x11MESA 12\n\x1d!\x00'),
  ...latin1.encode('Garçom: João\n\x1ba\x00${'-' * 32}\n'),
  ...latin1.encode('\x1bE\x012x Pão de queijo\x1bE\x00\n'),
  ...latin1.encode('\x1b-\x01sem lactose\x1b-\x00\n'),
  ...latin1.encode('\x1dB\x01 URGENTE \x1dB\x00\n\x1bM\x01Fonte B\x1bM\x00\n'),
  ...latin1.encode('\x1ba\x01\x1dv0\x00\x04\x00\x10\x00'),
  for (var i = 0; i < 16; i++)
    ...(i.isEven ? [0xAA, 0xAA, 0xAA, 0xAA] : [0x55, 0x55, 0x55, 0x55]),
  ...latin1.encode('\n\x1dh\x50\x1dw\x02\x1dH\x02\x1dk\x027891000315507\x00\n'),
  ...latin1.encode('\x1d(k\x03\x001C\x06\x1d(k\x16\x001P0https://exemplo.com'),
  ...latin1.encode('\x1d(k\x03\x001Q0\x1cp\x01\x00\n\x1dV\x00'),
];

/// O Align da animação de saída do papel da comanda com [text].
Align feedOf(WidgetTester tester, String text) => tester.widget<Align>(
  find
      .ancestor(
        of: find.byWidgetPredicate(
          (w) => w is ReceiptView && w.receipt.text == '$text\n',
        ),
        matching: find.byType(Align),
      )
      .first,
);

void main() {
  setUpAll(() async {
    final loader = FontLoader('ReceiptMono');
    for (final f in ['DejaVuSansMono', 'DejaVuSansMono-Bold']) {
      loader.addFont(
        Future.value(
          ByteData.sublistView(File('fonts/$f.ttf').readAsBytesSync()),
        ),
      );
    }
    await loader.load();
  });

  testWidgets('mostra a comanda e redesenha ao trocar 80 por 58 mm', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1200, 1000)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Servidor não iniciado: aqui só a tela interessa.
    final hub = PrinterHub(loadPrinters(null));
    await tester.pumpWidget(EmulatorApp(HomePage(hub)));
    expect(find.textContaining('Nenhuma comanda'), findsOneWidget);

    hub.submit(hub.printers.single, Uint8List.fromList(sample));
    await tester.pump();
    expect(tester.getSize(find.byType(ReceiptView)).width, 480);
    expect(find.textContaining('FS p'), findsOneWidget);
    await expectLater(
      find.byType(ReceiptView),
      matchesGoldenFile('goldens/receipt_80.png'),
    );

    await tester.runAsync(
      () => hub.update(hub.printers.single, name: 'Bar', port: 0, paperMm: 58),
    );
    await tester.pump();
    expect(tester.getSize(find.byType(ReceiptView)).width, 348);
    await expectLater(
      find.byType(ReceiptView),
      matchesGoldenFile('goldens/receipt_58.png'),
    );
    await tester.runAsync(hub.stop);
  });

  testWidgets('digitar texto imprime na impressora selecionada', (
    tester,
  ) async {
    final hub = PrinterHub(loadPrinters(null));
    await tester.pumpWidget(EmulatorApp(HomePage(hub)));
    await tester.tap(find.byTooltip('Digitar texto'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Olá');
    await tester.tap(find.text('Imprimir'));
    await tester.pumpAndSettle();
    expect(hub.printers.single.jobs.single.receipts.single.text, 'Olá\n');
    await tester.tap(find.byTooltip('Limpar'));
    await tester.pump();
    expect(find.byType(ReceiptView), findsNothing);
  });

  testWidgets('no celular a lista de impressoras vira menu', (tester) async {
    tester.view
      ..physicalSize = const Size(360, 700)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final hub = PrinterHub(loadPrinters(null));
    hub.submit(hub.printers.single, Uint8List.fromList(sample));
    await tester.pumpWidget(EmulatorApp(HomePage(hub)));
    expect(find.byType(ReceiptView), findsOneWidget);
    expect(find.text('Adicionar impressora'), findsNothing);
    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    expect(find.text('Adicionar impressora'), findsOneWidget);
  });

  testWidgets('até 3 impressoras lado a lado, escolhidas pelo usuário', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(1600, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final hub = PrinterHub([
      for (final (i, name) in ['Caixa', 'Cozinha', 'Bar', 'Copa'].indexed)
        Printer(name: name, port: 9100 + i, paperMm: i.isEven ? 80 : 58),
    ]);
    for (final p in hub.printers) {
      hub.submit(p, encodeText(p.name));
    }
    List<int>? saved;
    await tester.pumpWidget(
      EmulatorApp(
        HomePage(hub, shown: [9101], onShownChanged: (s) => saved = s),
      ),
    );
    Iterable<String> columns() => tester
        .widgetList<ReceiptView>(find.byType(ReceiptView))
        .map((v) => v.receipt.text.trim());
    expect(columns(), ['Cozinha']);

    Future<void> tap(String name) async {
      await tester.tap(find.bySemanticsLabel('Mostrar $name'));
      await tester.pump();
    }

    await tap('Caixa');
    await tap('Bar');
    expect(columns(), ['Cozinha', 'Caixa', 'Bar']);
    expect(find.byTooltip('Digitar texto'), findsNWidgets(3));
    // A quarta tira a mais antiga.
    await tap('Copa');
    expect(columns(), ['Caixa', 'Bar', 'Copa']);
    expect(saved, [9100, 9102, 9103]);
    // Desmarcar tira da tela, mas a última fica.
    await tap('Bar');
    await tap('Caixa');
    await tap('Copa');
    expect(columns(), ['Copa']);
    // Comandas de 80 mm encolhem para caber em três colunas.
    await tap('Caixa');
    await tap('Bar');
    final wide = find.byWidgetPredicate(
      (w) => w is ReceiptView && w.receipt.width == 576,
    );
    final size = tester.getSize(wide.first);
    final shown = tester.getSize(
      find.ancestor(of: wide.first, matching: find.byType(FittedBox)),
    );
    expect(shown.width, lessThan(size.width));
    expect(tester.takeException(), isNull);
  });

  testWidgets('impressora marcada que não existe mais é ignorada', (
    tester,
  ) async {
    final hub = PrinterHub(loadPrinters(null));
    await tester.pumpWidget(EmulatorApp(HomePage(hub, shown: const [1234])));
    expect(find.byTooltip('Digitar texto'), findsOneWidget);
  });

  testWidgets('só a comanda que chega depois sai da fenda animada', (
    tester,
  ) async {
    final hub = PrinterHub(loadPrinters(null));
    final printer = hub.printers.single;
    hub.submit(printer, encodeText('antiga'));
    await tester.pumpWidget(EmulatorApp(HomePage(hub)));
    double reveal(String text) => feedOf(tester, text).heightFactor!;
    expect(reveal('antiga'), 1);

    hub.submit(printer, encodeText('nova'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(reveal('nova'), inExclusiveRange(0, 1));
    expect(reveal('antiga'), 1);
    await tester.pumpAndSettle();
    expect(reveal('nova'), 1);
  });

  testWidgets('com redução de movimento a comanda aparece direto', (
    tester,
  ) async {
    final hub = PrinterHub(loadPrinters(null));
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: EmulatorApp(HomePage(hub)),
      ),
    );
    hub.submit(hub.printers.single, encodeText('nova'));
    await tester.pump();
    expect(feedOf(tester, 'nova').heightFactor, 1);
  });

  testWidgets('troca o tema pela lista lateral', (tester) async {
    addTearDown(() => themeMode.value = ThemeMode.system);
    await tester.pumpWidget(
      EmulatorApp(HomePage(PrinterHub(loadPrinters(null)))),
    );
    Brightness brightness() =>
        Theme.of(tester.element(find.text('Impressoras'))).brightness;
    await tester.tap(find.byTooltip('Tema escuro'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);
    await tester.tap(find.byTooltip('Tema claro'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
  });

  testWidgets('58 mm fica mais estreita que 80 mm lado a lado', (tester) async {
    tester.view
      ..physicalSize = const Size(1366, 768)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final hub = PrinterHub([
      Printer(name: 'Caixa', port: 9100, paperMm: 80),
      Printer(name: 'Bar', port: 9101, paperMm: 58),
    ]);
    for (final p in hub.printers) {
      hub.submit(p, encodeText(p.name));
    }
    await tester.pumpWidget(
      EmulatorApp(HomePage(hub, shown: const [9100, 9101])),
    );
    double shown(String text) => tester
        .getSize(
          find.ancestor(
            of: find.byWidgetPredicate(
              (w) => w is ReceiptView && w.receipt.text == '$text\n',
            ),
            matching: find.byType(FittedBox),
          ),
        )
        .width;
    expect(shown('Bar') / shown('Caixa'), closeTo(348 / 480, 0.01));
  });

  testWidgets('edita e remove pelo menu da impressora', (tester) async {
    final hub = PrinterHub(loadPrinters(null));
    await tester.pumpWidget(EmulatorApp(HomePage(hub)));
    await tester.tap(find.byTooltip('Opções de Caixa'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remover'));
    await tester.pumpAndSettle();
    expect(find.text('Remover Caixa?'), findsOneWidget);
  });

  testWidgets('tela de atualização mostra a versão e o link', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: UpdateRequiredPage(
          UpdateInfo('1.3.0', 'https://github.com/dono/repo/releases/v1.3.0'),
        ),
      ),
    );
    expect(find.text('Atualize para a versão 1.3.0'), findsOneWidget);
    expect(find.text('Baixar versão 1.3.0'), findsOneWidget);
    expect(
      find.text('https://github.com/dono/repo/releases/v1.3.0'),
      findsOneWidget,
    );
  });

  testWidgets('recusa porta repetida ou da API', (tester) async {
    final hub = PrinterHub(loadPrinters(null));
    await tester.pumpWidget(EmulatorApp(HomePage(hub)));
    await tester.tap(find.text('Adicionar impressora'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Cozinha');
    for (final (port, message) in [
      ('9100', 'Porta usada por outra impressora'),
      ('8080', 'Porta usada pela API HTTP'),
      ('80', 'Informe uma porta entre 1024 e 65535'),
    ]) {
      await tester.enterText(find.byType(TextFormField).last, port);
      await tester.tap(find.text('Salvar'));
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
    }
    expect(hub.printers, hasLength(1));
  });

  test('configuração salva e recuperada; inválida volta ao padrão', () {
    final saved = jsonEncode([Printer(name: 'Bar', port: 9101, paperMm: 58)]);
    expect(loadPrinters(saved).single.toJson(), {
      'name': 'Bar',
      'port': 9101,
      'paperMm': 58,
    });
    expect(loadPrinters('{').single.port, 9100);
  });
}
