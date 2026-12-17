import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:barcode/barcode.dart';

import 'code_pages.dart';

/// Elemento posicionado na comanda. Todas as medidas são em pontos (8 por mm).
sealed class ReceiptItem {
  ReceiptItem(this.x, this.y, this.width, this.height);
  int x, y;
  final int width, height;
}

class CharItem extends ReceiptItem {
  CharItem(
    super.x,
    super.y,
    super.width,
    super.height,
    this.char, {
    this.bold = false,
    this.underline = false,
    this.inverted = false,
  });
  final String char;
  final bool bold, underline, inverted;
}

/// Imagem de 1 bit: linhas de `(columns + 7) ~/ 8` bytes, bit alto à esquerda.
class BitmapItem extends ReceiptItem {
  BitmapItem(
    this.columns,
    this.rows,
    this.bits, {
    this.scaleX = 1,
    this.scaleY = 1,
  }) : super(0, 0, columns * scaleX, rows * scaleY);
  final int columns, rows, scaleX, scaleY;
  final Uint8List bits;

  bool isBlack(int column, int row) =>
      bits[row * ((columns + 7) ~/ 8) + (column >> 3)] &
          (0x80 >> (column & 7)) !=
      0;
}

class Receipt {
  Receipt(this.width);
  final int width;
  int height = 0;
  final List<ReceiptItem> items = [];

  /// O que uma impressora real faria e o emulador não faz, ou vice-versa.
  final Set<String> warnings = {};
  final StringBuffer _text = StringBuffer();
  String get text => _text.toString();
}

/// Converte texto comum em ESC/POS, usando a tabela CP1252.
Uint8List encodeText(String text) {
  final page = codePages[16]!;
  final out = BytesBuilder()..add([0x1B, 0x74, 16]);
  for (final rune in text.runes) {
    if (rune < 0x80) {
      if (rune >= 0x20 || rune == 0x0A || rune == 0x09) out.addByte(rune);
    } else {
      final i = page.indexOf(String.fromCharCode(rune));
      out.addByte(i < 0 || rune == 0xFFFD ? 0x3F : 0x80 + i);
    }
  }
  return out.takeBytes();
}

/// Interpreta [data] para uma área de impressão de [width] pontos.
/// Cada corte de papel encerra uma comanda.
List<Receipt> parseEscPos(Uint8List data, int width) =>
    _Parser(data, width).run();

class _EndOfData implements Exception {}

class _Parser {
  _Parser(this.data, this.paperWidth) : receipt = Receipt(paperWidth) {
    _reset();
  }

  final Uint8List data;
  final int paperWidth;
  final List<Receipt> done = [];
  Receipt receipt;
  int pos = 0;

  final List<ReceiptItem> line = [];
  final StringBuffer lineText = StringBuffer();
  bool lineStarted = false;
  int x = 0, y = 0;

  // Estado definido pelos comandos. shortcut: volta ao padrão a cada trabalho,
  // manter entre trabalhos se algum PDV depender disso.
  late bool fontB, bold, doubleStrike, underline, inverted;
  late int scaleX, scaleY, charSpacing, align, lineSpacing, codePage;
  late int marginLeft;
  late int? areaWidth;
  late List<int> tabs;
  late int barModule, barHeight, barText;
  late bool barTextFontB;
  late int qrModule;
  late BarcodeQRCorrectionLevel qrLevel;
  Uint8List qrData = Uint8List(0);
  BitmapItem? storedImage;

  void _reset() {
    line.clear();
    lineText.clear();
    lineStarted = false;
    x = 0;
    fontB = bold = doubleStrike = underline = inverted = false;
    scaleX = scaleY = 1;
    charSpacing = align = codePage = marginLeft = 0;
    lineSpacing = 30;
    areaWidth = null;
    tabs = [for (var i = 8; i < 256; i += 8) i * 12];
    barModule = 3;
    barHeight = 162;
    barText = 0;
    barTextFontB = false;
    qrModule = 3;
    qrLevel = BarcodeQRCorrectionLevel.low;
  }

  int get printWidth {
    final available = max(1, paperWidth - marginLeft);
    return min(available, max(1, areaWidth ?? available));
  }

  int get charWidth => ((fontB ? 9 : 12) + charSpacing) * scaleX;

  List<Receipt> run() {
    try {
      while (pos < data.length) {
        _step();
      }
    } on _EndOfData {
      receipt.warnings.add('Comando incompleto no fim dos dados');
    }
    _cut();
    return done;
  }

  int _byte() => pos < data.length ? data[pos++] : throw _EndOfData();
  int _word() => _byte() | _byte() << 8;

  Uint8List _take(int length) {
    if (length > data.length - pos) {
      pos = data.length;
      throw _EndOfData();
    }
    return Uint8List.sublistView(data, pos, pos += length);
  }

  void _unsupported(String command) =>
      receipt.warnings.add('Comando não suportado: $command');

  static String _name(String prefix, int code) => code > 0x20 && code < 0x7F
      ? '$prefix ${String.fromCharCode(code)}'
      : '$prefix 0x${code.toRadixString(16).padLeft(2, '0').toUpperCase()}';

  void _step() {
    final b = _byte();
    switch (b) {
      case 0x0A:
        _lineFeed(1);
      case 0x09:
        for (final tab in tabs) {
          if (tab > x && tab < printWidth) {
            x = tab;
            lineStarted = true;
            lineText.write('\t');
            break;
          }
        }
      case 0x10:
        _dle();
      case 0x1B:
        _esc();
      case 0x1C:
        _fs();
      case 0x1D:
        _gs();
      case >= 0x20 && < 0x7F:
        _char(String.fromCharCode(b));
      case >= 0x80:
        _char(codePages[codePage]![b - 0x80]);
    }
  }

  void _char(String char) {
    final w = charWidth;
    if (x > 0 && x + w > printWidth) _flushLine();
    line.add(
      CharItem(
        x,
        0,
        w,
        (fontB ? 17 : 24) * scaleY,
        char,
        bold: bold || doubleStrike,
        underline: underline,
        inverted: inverted,
      ),
    );
    lineText.write(char);
    lineStarted = true;
    x += w;
  }

  /// Imprime a linha pendente, alinhada pela base, e avança o papel.
  void _flushLine([int? spacing]) {
    final tallest = line.fold(0, (h, item) => max(h, item.height));
    final offset = marginLeft + _alignOffset(x);
    for (final item in line) {
      item
        ..x += offset
        ..y = y + tallest - item.height;
    }
    receipt.items.addAll(line);
    receipt._text.writeln(lineText);
    y += max(spacing ?? lineSpacing, tallest);
    receipt.height = max(receipt.height, y);
    line.clear();
    lineText.clear();
    lineStarted = false;
    x = 0;
  }

  int _alignOffset(int contentWidth) {
    final free = max(0, printWidth - contentWidth);
    return switch (align) {
      1 => free ~/ 2,
      2 => free,
      _ => 0,
    };
  }

  void _feed(int dots) {
    y += dots;
    receipt.height = max(receipt.height, y);
  }

  void _lineFeed(int lines) {
    if (lineStarted) {
      _flushLine();
      lines--;
    }
    if (lines <= 0) return;
    _feed(lines * lineSpacing);
    receipt._text.write('\n' * lines);
  }

  void _cut() {
    if (lineStarted) _flushLine();
    if (receipt.items.isNotEmpty || receipt.warnings.isNotEmpty) {
      done.add(receipt);
    }
    receipt = Receipt(paperWidth);
    y = 0;
  }

  void _block(BitmapItem image) {
    if (lineStarted) _flushLine();
    image
      ..x = marginLeft + _alignOffset(image.width)
      ..y = y;
    receipt.items.add(image);
    _feed(image.height);
  }

  void _dle() {
    switch (_byte()) {
      case 0x04 || 0x05:
        _byte(); // Status em tempo real: respondido em server.dart.
      case 0x14:
        _take(3); // Pulso de gaveta em tempo real.
      case final c:
        _unsupported(_name('DLE', c));
    }
  }

  void _esc() {
    final c = _byte();
    switch (String.fromCharCode(c)) {
      case '@':
        _reset();
      case '!':
        final n = _byte();
        fontB = n & 0x01 != 0;
        bold = n & 0x08 != 0;
        scaleY = n & 0x10 != 0 ? 2 : 1;
        scaleX = n & 0x20 != 0 ? 2 : 1;
        underline = n & 0x80 != 0;
      case 'E':
        bold = _byte() & 1 != 0;
      case 'G':
        doubleStrike = _byte() & 1 != 0;
      case '-':
        underline = const {1, 2, 49, 50}.contains(_byte());
      case 'M':
        fontB = const {1, 49}.contains(_byte());
      case 'a':
        final n = _byte() & 0x0F;
        // Como na impressora, só vale no início da linha.
        if (!lineStarted && n <= 2) align = n;
      case 't':
        final n = _byte();
        if (codePages.containsKey(n)) {
          codePage = n;
        } else {
          _unsupported('ESC t $n (tabela de caracteres)');
        }
      case ' ':
        charSpacing = _byte();
      case '2':
        lineSpacing = 30;
      case '3':
        lineSpacing = _byte();
      case 'J':
        final n = _byte();
        lineStarted ? _flushLine(n) : _feed(n);
      case 'd':
        _lineFeed(_byte());
      case 'D':
        final unit = charWidth;
        tabs = [];
        for (var n = _byte(); n != 0; n = _byte()) {
          tabs.add(n * unit);
        }
      case r'$':
        _moveTo(_word());
      case r'\':
        final n = _word();
        _moveTo(x + (n >= 0x8000 ? n - 0x10000 : n));
      case '*':
        _columnImage();
      case 'i' || 'm':
        _cut();
      case 'p':
        _take(3); // Gaveta.
      case '=' || '?':
        _byte();
      case 'c':
        _take(2); // Sensores de papel e botões do painel.
      case 'B':
        _take(2); // Bipe.
      case 'R':
        if (_byte() != 0) _unsupported('ESC R (caracteres internacionais)');
      case 'V' || '{' || '%':
        if (_byte() & 0x0F != 0) _unsupported(_name('ESC', c));
      case 'r' || 'K' || 'e' || 'T':
        _byte();
        _unsupported(_name('ESC', c));
      case 'W':
        _take(8);
        _unsupported('ESC W (modo página)');
      case '&':
        final rows = _byte(), first = _byte(), last = _byte();
        for (var i = first; i <= last; i++) {
          _take(rows * _byte());
        }
        _unsupported('ESC & (caracteres do usuário)');
      case '(':
        final fn = _byte();
        _take(_word());
        _unsupported(_name('ESC (', fn));
      case 'S':
        break; // Modo padrão, o único que existe aqui.
      default:
        _unsupported(_name('ESC', c));
    }
  }

  void _moveTo(int target) {
    if (target < 0 || target > printWidth) return;
    if (target > x) lineText.write(' ');
    x = target;
    lineStarted = true;
  }

  void _fs() {
    final c = _byte();
    switch (String.fromCharCode(c)) {
      case '.' || '&':
        break; // Liga/desliga modo kanji.
      case '!' || 'C' || '-' || 'W':
        _byte();
      case 'S':
        _take(2);
      case 'p':
        _take(2);
        _unsupported('FS p (logo gravado na impressora)');
      case 'q':
        for (var n = _byte(); n > 0; n--) {
          _take(_word() * _word() * 8);
        }
        _unsupported('FS q (gravação de logo)');
      case '(':
        final fn = _byte();
        _take(_word());
        _unsupported(_name('FS (', fn));
      default:
        _unsupported(_name('FS', c));
    }
  }

  void _gs() {
    final c = _byte();
    switch (String.fromCharCode(c)) {
      case '!':
        final n = _byte();
        scaleX = (n >> 4 & 7) + 1;
        scaleY = (n & 7) + 1;
      case 'B':
        inverted = _byte() & 1 != 0;
      case 'L':
        final n = _word();
        if (!lineStarted) marginLeft = min(n, paperWidth - 1);
      case 'W':
        final n = _word();
        if (!lineStarted) areaWidth = n;
      case 'V':
        final m = _byte();
        if (m >= 65) _byte(); // Avanço até a lâmina: sem efeito visual.
        _cut();
      case 'v':
        _rasterImage();
      case 'k':
        _barcode();
      case 'h':
        barHeight = max(1, _byte());
      case 'w':
        barModule = _byte().clamp(1, 6);
      case 'H':
        barText = _byte() & 3;
      case 'f':
        barTextFontB = _byte() & 1 != 0;
      case '(':
        final fn = _byte();
        final args = _take(_word());
        switch (String.fromCharCode(fn)) {
          case 'k':
            _symbol(args);
          case 'L':
            _graphics(args);
          default:
            _unsupported(_name('GS (', fn));
        }
      case '8':
        final fn = _byte();
        final args = _take(_word() | _word() << 16);
        fn == 0x4C ? _graphics(args) : _unsupported(_name('GS 8', fn));
      case 'r' || 'I':
        _byte(); // Consultas de status e identificação.
      case 'b':
        _byte(); // Suavização.
      case 'a':
        if (_byte() != 0) _unsupported('GS a (status automático)');
      case 'P':
        if (_word() != 0) _unsupported('GS P (unidade de movimento)');
      case '*':
        _take(_byte() * _byte() * 8);
        _unsupported('GS * (imagem em memória)');
      case '/':
        _byte();
        _unsupported('GS / (imagem em memória)');
      case '^':
        _take(3);
        _unsupported('GS ^ (macro)');
      case 'T':
        _byte();
      case r'$' || r'\':
        _take(2);
        _unsupported(_name('GS', c));
      default:
        _unsupported(_name('GS', c));
    }
  }

  /// ESC * m nL nH: imagem em colunas, impressa como parte da linha.
  void _columnImage() {
    final mode = _byte();
    final columns = _word();
    final bytesPerColumn = mode >= 32 ? 3 : 1;
    final source = _take(columns * bytesPerColumn);
    if (columns == 0) return;
    final rows = bytesPerColumn * 8;
    final stride = (columns + 7) ~/ 8;
    final bits = Uint8List(stride * rows);
    for (var col = 0; col < columns; col++) {
      for (var row = 0; row < rows; row++) {
        final byte = source[col * bytesPerColumn + (row >> 3)];
        if (byte & (0x80 >> (row & 7)) != 0) {
          bits[row * stride + (col >> 3)] |= 0x80 >> (col & 7);
        }
      }
    }
    final image = BitmapItem(
      columns,
      rows,
      bits,
      scaleX: mode & 1 == 0 ? 2 : 1,
      scaleY: bytesPerColumn == 1 ? 3 : 1,
    )..x = x;
    line.add(image);
    lineStarted = true;
    x += image.width;
  }

  /// GS v 0 m xL xH yL yH: imagem em linhas.
  void _rasterImage() {
    _byte();
    final mode = _byte();
    final stride = _word();
    final rows = _word();
    final bits = _take(stride * rows);
    if (bits.isEmpty) return;
    _block(
      BitmapItem(
        stride * 8,
        rows,
        bits,
        scaleX: mode & 1 != 0 ? 2 : 1,
        scaleY: mode & 2 != 0 ? 2 : 1,
      ),
    );
  }

  /// GS ( L e GS 8 L: guarda a imagem (função 112) e imprime (função 50).
  void _graphics(Uint8List args) {
    if (args.length < 2) return;
    switch (args[1]) {
      case 112 when args.length >= 10:
        final columns = args[6] | args[7] << 8;
        final rows = args[8] | args[9] << 8;
        final bits = Uint8List.sublistView(args, 10);
        if (columns == 0 ||
            rows == 0 ||
            bits.length < (columns + 7) ~/ 8 * rows) {
          receipt.warnings.add('Imagem inválida (GS ( L)');
          return;
        }
        storedImage = BitmapItem(
          columns,
          rows,
          bits,
          scaleX: args[3] == 2 ? 2 : 1,
          scaleY: args[4] == 2 ? 2 : 1,
        );
      case 2 || 50:
        final image = storedImage;
        storedImage = null;
        if (image != null) _block(image);
      default:
        _unsupported('GS ( L função ${args[1]}');
    }
  }

  /// GS ( k: códigos 2D. Só QR Code (cn = 49).
  void _symbol(Uint8List args) {
    if (args.length < 3) return;
    if (args[0] != 49) {
      _unsupported('GS ( k tipo ${args[0]} (só QR Code)');
      return;
    }
    switch (args[1]) {
      case 65:
        break; // Modelo do QR.
      case 67:
        qrModule = args[2].clamp(1, 16);
      case 69:
        qrLevel = switch (args[2]) {
          49 => BarcodeQRCorrectionLevel.medium,
          50 => BarcodeQRCorrectionLevel.quartile,
          51 => BarcodeQRCorrectionLevel.high,
          _ => BarcodeQRCorrectionLevel.low,
        };
      case 80:
        qrData = Uint8List.sublistView(args, 3);
      case 81:
        if (qrData.isEmpty) {
          receipt.warnings.add('QR Code sem dados');
          return;
        }
        final image = _rasterize(
          Barcode.qrCode(errorCorrectLevel: qrLevel),
          qrData,
          qrModule,
        );
        if (image != null) _block(image);
      default:
        _unsupported('GS ( k função ${args[1]}');
    }
  }

  void _barcode() {
    final type = _byte();
    final Uint8List raw;
    if (type >= 65) {
      raw = _take(_byte());
    } else {
      final end = data.indexOf(0, pos);
      raw = _take((end < 0 ? data.length : end) - pos);
      _byte();
    }
    var content = latin1.decode(raw);
    final code = switch (type) {
      0 || 65 => Barcode.upcA(),
      1 || 66 => Barcode.upcE(),
      2 || 67 => Barcode.ean13(),
      3 || 68 => Barcode.ean8(),
      4 || 69 => Barcode.code39(),
      5 || 70 => Barcode.itf(),
      6 || 71 => Barcode.codabar(explicitStartStop: true),
      72 => Barcode.code93(),
      73 => Barcode.code128(),
      _ => null,
    };
    if (code == null) {
      _unsupported('GS k tipo $type');
      return;
    }
    if (type == 73) content = _code128Text(content);
    if (type == 4 || type == 69) content = content.replaceAll('*', '');

    final image = _rasterize(code, utf8.encode(content), barModule, barHeight);
    if (image == null) return;
    if (lineStarted) _flushLine();
    if (barText & 1 != 0) _caption(content);
    _block(image);
    if (barText & 2 != 0) _caption(content);
  }

  /// Remove os seletores `{A`, `{B` e `{C`. No conjunto C cada byte vale dois
  /// dígitos. A biblioteca escolhe de novo os conjuntos ao codificar.
  String _code128Text(String raw) {
    final out = StringBuffer();
    var setC = false;
    for (var i = 0; i < raw.length; i++) {
      if (raw[i] == '{' && i + 1 < raw.length) {
        final selector = raw[++i];
        switch (selector) {
          case 'A' || 'B' || 'C':
            setC = selector == 'C';
          case '{':
            out.write('{');
          default:
            receipt.warnings.add('CODE128: "{$selector" ignorado');
        }
      } else if (setC) {
        out.write('${raw.codeUnitAt(i)}'.padLeft(2, '0'));
      } else {
        out.write(raw[i]);
      }
    }
    return out.toString();
  }

  void _caption(String text) {
    final w = barTextFontB ? 9 : 12, h = barTextFontB ? 17 : 24;
    var left = marginLeft + _alignOffset(text.length * w);
    for (final char in text.split('')) {
      receipt.items.add(CharItem(left, y, w, h, char));
      left += w;
    }
    receipt._text.writeln(text);
    _feed(h);
  }

  /// Desenha o código com [module] pontos por módulo. Sem [height] é 2D.
  BitmapItem? _rasterize(
    Barcode code,
    Uint8List content,
    int module, [
    int? height,
  ]) {
    final List<BarcodeBar> bars;
    try {
      code.verifyBytes(content);
      bars = code
          .makeBytes(content, width: 1, height: 1)
          .whereType<BarcodeBar>()
          .toList();
    } catch (e) {
      receipt.warnings.add('${code.name}: dados inválidos ($e)');
      return null;
    }
    if (bars.isEmpty) return null;
    // Todo código tem ao menos uma barra de um módulo, que dá a escala.
    final modules = (1 / bars.map((b) => b.width).reduce(min)).round();
    final columns = modules * module;
    if (columns > printWidth) {
      receipt.warnings.add(
        '${code.name} não impresso: ocupa $columns pontos, '
        'a área tem $printWidth',
      );
      return null;
    }
    final rows = height == null ? modules : 1;
    final stride = (modules + 7) ~/ 8;
    final bits = Uint8List(stride * rows);
    for (final bar in bars.where((b) => b.black)) {
      final row = height == null ? (bar.top * modules).round() : 0;
      final left = (bar.left * modules).round();
      for (var c = left; c < left + (bar.width * modules).round(); c++) {
        bits[row * stride + (c >> 3)] |= 0x80 >> (c & 7);
      }
    }
    return BitmapItem(
      modules,
      rows,
      bits,
      scaleX: module,
      scaleY: height ?? module,
    );
  }
}
