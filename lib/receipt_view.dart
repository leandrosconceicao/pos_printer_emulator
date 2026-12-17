import 'package:flutter/material.dart';

import 'escpos.dart';

/// Pixels na tela por ponto da impressora.
const _scale = 0.75;

/// Margem não imprimível: 5 mm de cada lado na bobina de 58, 4 mm na de 80.
double _margin(int width) => width == 384 ? 40 : 32;

class ReceiptView extends StatelessWidget {
  const ReceiptView(this.receipt, {super.key});
  final Receipt receipt;

  @override
  Widget build(BuildContext context) {
    final margin = _margin(receipt.width);
    return Semantics(
      label: receipt.text,
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size(
            (receipt.width + 2 * margin) * _scale,
            (receipt.height + 2 * margin) * _scale,
          ),
          painter: _ReceiptPainter(receipt, margin),
        ),
      ),
    );
  }
}

class _ReceiptPainter extends CustomPainter {
  _ReceiptPainter(this.receipt, this.margin);
  final Receipt receipt;
  final double margin;

  static const _ink = Color(0xFF1A1A1A);
  static final _inkPaint = Paint()
    ..color = _ink
    ..isAntiAlias = false;
  static final _glyphs = <(String, bool, bool), TextPainter>{};
  static final _bitmaps = Expando<Path>();

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFDFDFB))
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

  @override
  bool shouldRepaint(_ReceiptPainter old) => old.receipt != receipt;
}
