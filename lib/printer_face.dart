import 'package:flutter/material.dart';

import 'printer.dart';
import 'theme.dart';

/// Frente da impressora no topo da coluna: luz de status, nome, ações e a
/// fenda de onde o papel sai.
class PrinterFace extends StatelessWidget {
  const PrinterFace(
    this.printer, {
    super.key,
    required this.onClear,
    required this.onType,
    this.slotWidth,
  });

  final Printer printer;
  final VoidCallback? onClear;
  final VoidCallback onType;

  /// Largura do papel na tela. Nula: a fenda ocupa a frente toda.
  final double? slotWidth;

  @override
  Widget build(BuildContext context) {
    final colors = PrinterColors.of(context);
    final ok = printer.online && printer.error == null;
    final light = ok ? PrinterColors.online : PrinterColors.warning;
    final text = Theme.of(context).textTheme;
    return Material(
      color: colors.body,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(
              children: [
                Tooltip(
                  message: ok ? 'Online' : 'Com problema',
                  child: Semantics(
                    label: ok ? 'Online' : 'Com problema',
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: light,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: light.withValues(alpha: 0.6),
                            blurRadius: 6,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        printer.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleMedium?.copyWith(
                          color: colors.onBody,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        printer.error ??
                            'Porta ${printer.port}, ${printer.paperMm}\u00a0mm',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall?.copyWith(
                          color: printer.error == null
                              ? colors.onBodyMuted
                              : PrinterColors.warning,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Limpar',
                  color: colors.onBody,
                  disabledColor: colors.onBodyMuted.withValues(alpha: 0.4),
                  onPressed: onClear,
                  icon: const Icon(Icons.clear_all),
                ),
                IconButton(
                  tooltip: 'Digitar texto',
                  color: colors.onBody,
                  onPressed: onType,
                  icon: const Icon(Icons.keyboard),
                ),
              ],
            ),
          ),
          // A fenda: uma faixa escura com a borda de baixo iluminada, um pouco
          // mais larga que o papel.
          Container(
            height: 6,
            width: slotWidth == null ? null : slotWidth! + 16,
            margin: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            decoration: BoxDecoration(
              color: colors.slot,
              borderRadius: BorderRadius.circular(3),
              border: Border(
                bottom: BorderSide(
                  color: colors.onBodyMuted.withValues(alpha: 0.35),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Faz a comanda sair da fenda na velocidade de avanço do papel.
/// Sem [animate], ou com a redução de movimento do sistema, aparece direto.
class FeedIn extends StatefulWidget {
  const FeedIn({
    super.key,
    required this.animate,
    required this.paperDots,
    required this.child,
  });

  final bool animate;

  /// Altura da comanda em pontos, que define a duração.
  final int paperDots;
  final Widget child;

  @override
  State<FeedIn> createState() => _FeedInState();
}

class _FeedInState extends State<FeedIn> with SingleTickerProviderStateMixin {
  // Cerca de 200 mm/s, como uma térmica comum, limitado para não arrastar.
  late final _controller = AnimationController(
    vsync: this,
    duration: Duration(
      milliseconds: (widget.paperDots / 1.6).clamp(250, 1000).round(),
    ),
  );
  late final _reveal = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOut,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = !widget.animate || MediaQuery.disableAnimationsOf(context);
    if (still) {
      _controller.value = 1;
    } else if (_controller.isDismissed) {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _reveal.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRect(
    child: AnimatedBuilder(
      animation: _reveal,
      // O fim do papel aparece primeiro, como quando ele desce da fenda.
      builder: (_, child) => Align(
        alignment: Alignment.bottomCenter,
        heightFactor: _reveal.value,
        child: child,
      ),
      child: widget.child,
    ),
  );
}
