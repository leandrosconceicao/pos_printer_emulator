import 'dart:typed_data';

import 'escpos.dart';

const maxReceipts = 200;

/// Código de fechamento do WebSocket quando o token não confere.
const wsUnauthorized = 4401;

/// Um trabalho recebido. Guarda os bytes originais para redesenhar se a
/// largura da bobina mudar.
class Job {
  Job(this.data, this.time, this.receipts);
  final DateTime time;
  final Uint8List data;
  List<Receipt> receipts;
}

class Printer {
  Printer({required this.name, required this.port, required this.paperMm});

  Printer.fromJson(Map<String, dynamic> json)
    : name = json['name'] as String,
      port = json['port'] as int,
      paperMm = json['paperMm'] as int;

  String name;

  /// Porta TCP. Também identifica a impressora na API e na versão web.
  int port;

  /// 58 ou 80.
  int paperMm;

  bool online = false;
  String? error;
  final List<Job> jobs = [];

  /// Área de impressão em pontos: 48 mm na bobina de 58 e 72 mm na de 80.
  int get dots => paperMm == 58 ? 384 : 576;

  Map<String, dynamic> toJson() => {
    'name': name,
    'port': port,
    'paperMm': paperMm,
  };

  /// Nulo quando não há o que imprimir: só consultas de status, por exemplo.
  Job? addJob(Uint8List data, DateTime time) {
    final receipts = parseEscPos(data, dots);
    if (receipts.isEmpty) return null;
    final job = Job(data, time, receipts);
    jobs.add(job);
    var total = jobs.fold(0, (n, job) => n + job.receipts.length);
    while (total > maxReceipts && jobs.length > 1) {
      total -= jobs.removeAt(0).receipts.length;
    }
    return job;
  }
}

/// O que a tela precisa: no desktop as impressoras rodam no próprio processo
/// (`PrinterHub`), na web ficam no servidor (`RemoteHub`).
abstract class Hub {
  List<Printer> get printers;
  int get httpPort;

  /// Problema geral a mostrar na tela, como perda de conexão.
  String? get error;

  /// Avisa que algo mudou.
  Stream<void> get changes;

  String howToSend(Printer printer);

  Future<void> add(Printer printer);
  Future<void> update(
    Printer printer, {
    required String name,
    required int port,
    required int paperMm,
  });
  Future<void> remove(Printer printer);
  void clear(Printer printer);
  void submit(Printer printer, Uint8List data);

  /// Mensagem de erro, ou nulo se [port] serve para [printer].
  String? validatePort(int? port, Printer? printer) {
    if (port == null || port < 1024 || port > 65535) {
      return 'Informe uma porta entre 1024 e 65535';
    }
    if (port == httpPort) return 'Porta usada pela API HTTP';
    if (printers.any((p) => p != printer && p.port == port)) {
      return 'Porta usada por outra impressora';
    }
    return null;
  }
}
