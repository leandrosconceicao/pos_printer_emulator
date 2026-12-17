import 'package:flutter/material.dart';

/// Tema escolhido na tela. Começa seguindo o sistema.
final themeMode = ValueNotifier(ThemeMode.system);

/// Cores da impressora e da bancada, que o Material não tem.
@immutable
class PrinterColors extends ThemeExtension<PrinterColors> {
  const PrinterColors({
    required this.bench,
    required this.body,
    required this.slot,
    required this.paper,
    required this.onBody,
    required this.onBodyMuted,
  });

  /// Fundo onde as comandas ficam.
  final Color bench;

  /// Corpo grafite da impressora.
  final Color body;

  /// Fenda de saída do papel.
  final Color slot;
  final Color paper;
  final Color onBody;
  final Color onBodyMuted;

  static const online = Color(0xFF3DBE6B);
  static const warning = Color(0xFFF2A33A);

  static const light = PrinterColors(
    bench: Color(0xFFD5DADE),
    body: Color(0xFF34393E),
    slot: Color(0xFF15181B),
    paper: Color(0xFFFCFCF8),
    onBody: Color(0xFFF3F5F6),
    onBodyMuted: Color(0xFFA9B1B8),
  );

  static const dark = PrinterColors(
    bench: Color(0xFF1D2226),
    body: Color(0xFF3B4147),
    slot: Color(0xFF101315),
    // Um pouco menos brilhante, para não ofuscar no escuro.
    paper: Color(0xFFF1F1EC),
    onBody: Color(0xFFF3F5F6),
    onBodyMuted: Color(0xFFA9B1B8),
  );

  static PrinterColors of(BuildContext context) =>
      Theme.of(context).extension<PrinterColors>() ?? light;

  @override
  PrinterColors copyWith() => this;

  @override
  PrinterColors lerp(PrinterColors? other, double t) {
    if (other == null) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return PrinterColors(
      bench: mix(bench, other.bench),
      body: mix(body, other.body),
      slot: mix(slot, other.slot),
      paper: mix(paper, other.paper),
      onBody: mix(onBody, other.onBody),
      onBodyMuted: mix(onBodyMuted, other.onBodyMuted),
    );
  }
}

ThemeData buildTheme(Brightness brightness) => ThemeData(
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF2F5D62),
    brightness: brightness,
  ),
  fontFamily: 'Barlow',
  extensions: [
    brightness == Brightness.light ? PrinterColors.light : PrinterColors.dark,
  ],
);
