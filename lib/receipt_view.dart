import 'package:flutter/material.dart';

import 'escpos.dart';

/// Pixels na tela por ponto da impressora.
const _scale = 0.75;

/// Margem não imprimível: 5 mm de cada lado na bobina de 58, 4 mm na de 80.
double _margin(int width) => width == 384 ? 40 : 32;

/// Profundidade e largura dos dentes do corte serrilhado, em pixels.
const _tooth = 6.0;
const _toothWidth = 10.0;

/// Tamanho do papel na tela, sem redução, para [dots] de área de impressão.
double paperWidth(int dots) => (dots + 2 * _margin(dots)) * _scale;

Size receiptSize(Receipt receipt) => Size(
  paperWidth(receipt.width),
  (receipt.height + 2 * _margin(receipt.width)) * _scale + _tooth,
);

class ReceiptView extends StatelessWidget {
  const ReceiptView(
    this.receipt, {
    super.key,
    this.paper = const Color(0xFFFCFCF8),
  });
  final Receipt receipt;
  final Color paper;

  @override
  Widget build(BuildContext context) {
    final margin = _margin(receipt.width);
    return Semantics(
      label: receipt.text,
      child: RepaintBoundary(
        child: CustomPaint(
          size: receiptSize(receipt),
          painter: _ReceiptPainter(receipt, margin, paper),
        ),
      ),
    );
  }
}

class _ReceiptPainter extends CustomPainter {
  _ReceiptPainter(this.receipt, this.margin, this.paper);
  final Receipt receipt;
  final double margin;
  final Color paper;

  static const _ink = Color(0xFF1A1A1A);
  static final _inkPaint = Paint()
    ..color = _ink
    ..isAntiAlias = false;
  static final _glyphs = <(String, bool, bool), TextPainter>{};
  static final _bitmaps = Expando<Path>();

  @override
  void paint(Canvas canvas, Size size) {
    final sheet = _sheet(size);
    canvas
      ..drawShadow(sheet, Colors.black, 2, false)
      ..drawPath(sheet, Paint()..color = paper)
      ..scale(_scale)
      ..translate(margin, margin)
      // A impressora corta o que passa da área de impressão.
      ..clipRect(
        Rect.fromLTWH(
          0,
          0,
          receipt.width.toDouble(),
          receipt.height.toDouble(),
        ),
      );
    for (final item in receipt.items) {
      switch (item) {
        case CharItem():
          _paintChar(canvas, item);
        case BitmapItem():
          canvas
            ..save()
            ..translate(item.x.toDouble(), item.y.toDouble())
            ..scale(item.scaleX.toDouble(), item.scaleY.toDouble())
            ..drawPath(_bitmaps[item] ??= _bitmapPath(item), _inkPaint)
            ..restore();
      }
    }
  }

  void _paintChar(Canvas canvas, CharItem item) {
    final cell = Rect.fromLTWH(
      item.x.toDouble(),
      item.y.toDouble(),
      item.width.toDouble(),
      item.height.toDouble(),
    );
    if (item.inverted) canvas.drawRect(cell, _inkPaint);
    if (item.underline) {
      canvas.drawRect(
        Rect.fromLTWH(cell.left, cell.bottom - 2, cell.width, 2),
        _inkPaint,
      );
    }
    if (item.char == ' ') return;
    final glyph = _glyphs[(item.char, item.bold, item.inverted)] ??=
        TextPainter(
          textDirection: TextDirection.ltr,
          text: TextSpan(
            text: item.char,
            style: TextStyle(
              fontFamily: 'ReceiptMono',
              fontSize: 20,
              fontWeight: item.bold ? FontWeight.bold : FontWeight.normal,
              color: item.inverted ? Colors.white : _ink,
            ),
          ),
        )..layout();
    if (glyph.width == 0) return;
    canvas
      ..save()
      ..translate(cell.left, cell.top)
      ..scale(cell.width / glyph.width, cell.height / glyph.height);
    glyph.paint(canvas, Offset.zero);
    canvas.restore();
  }

  static Path _bitmapPath(BitmapItem item) {
    final path = Path();
    for (var row = 0; row < item.rows; row++) {
      for (var col = 0; col < item.columns; col++) {
        if (!item.isBlack(col, row)) continue;
        final start = col;
        while (col < item.columns && item.isBlack(col, row)) {
          col++;
        }
        path.addRect(
          Rect.fromLTRB(
            start.toDouble(),
            row.toDouble(),
            col.toDouble(),
            row + 1,
          ),
        );
      }
    }
    return path;
  }

  /// Folha com o pé serrilhado, como o corte da guilhotina.
  static Path _sheet(Size size) {
    final bottom = size.height - _tooth;
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, bottom);
    final teeth = (size.width / _toothWidth).round();
    final step = size.width / teeth;
    for (var i = teeth; i > 0; i--) {
      path
        ..lineTo((i - 0.5) * step, size.height)
        ..lineTo((i - 1) * step, bottom);
    }
    return path..close();
  }

  @override
  bool shouldRepaint(_ReceiptPainter old) =>
      old.receipt != receipt || old.paper != paper;
}
