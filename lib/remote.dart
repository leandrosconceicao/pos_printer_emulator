import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'printer.dart';

/// Espelho, na página web, das impressoras que rodam em `bin/server.dart`.
class RemoteHub extends Hub {
  RemoteHub(this.server, this.token) {
    unawaited(_connect());
  }

  final Uri server;
  final String token;

  @override
  List<Printer> printers = [];
  @override
  int httpPort = 0;
  @override
  String? error;

  /// Já recebeu o estado do servidor ao menos uma vez.
  bool ready = false;

  /// O servidor recusou o token.
  bool rejected = false;

  bool _closed = false;
  bool _connected = false;
  WebSocketChannel? _channel;

  /// Ações feitas sem conexão, enviadas quando ela volta.
  final List<String> _pending = [];
  final _changes = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  String howToSend(Printer printer) =>
      'Envie um POST com o token para '
      '${server.replace(scheme: server.isScheme('wss') ? 'https' : 'http', path: '/print/${printer.port}')}';

  Future<void> _connect() async {
    while (!_closed && !rejected) {
      final channel = _channel = WebSocketChannel.connect(server);
      try {
        await channel.ready;
        channel.sink.add(jsonEncode({'token': token}));
        await for (final message in channel.stream) {
          _receive(jsonDecode(message as String) as Map<String, dynamic>);
        }
      } catch (_) {
        // Servidor fora do ar: tenta de novo abaixo.
      }
      _connected = false;
      if (_closed) return;
      rejected = channel.closeCode == wsUnauthorized;
      error = 'Sem conexão com o servidor em $server. Tentando de novo.';
      _changes.add(null);
      if (!rejected) await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  void _receive(Map<String, dynamic> json) {
    if (json['job'] case final Map<String, dynamic> job) {
      printers
          .where((p) => p.port == json['port'])
          .firstOrNull
          ?.addJob(base64Decode(job['data'] as String), _time(job));
    } else {
      httpPort = json['httpPort'] as int;
      printers = [
        for (final p in (json['printers'] as List).cast<Map<String, dynamic>>())
          _printer(p),
      ];
      ready = true;
      error = null;
      if (!_connected) {
        _connected = true;
        _pending
          ..forEach(_channel!.sink.add)
          ..clear();
      }
    }
    _changes.add(null);
  }

  static DateTime _time(Map<String, dynamic> job) =>
      DateTime.fromMillisecondsSinceEpoch(job['time'] as int);

  static Printer _printer(Map<String, dynamic> json) {
    final printer = Printer.fromJson(json)
      ..online = json['online'] as bool
      ..error = json['error'] as String?;
    for (final job in (json['jobs'] as List).cast<Map<String, dynamic>>()) {
      printer.addJob(base64Decode(job['data'] as String), _time(job));
    }
    return printer;
  }

  void _send(String action, {Printer? target, Printer? printer, String? data}) {
    final message = jsonEncode({
      'action': action,
      'target': ?target?.port,
      'printer': ?printer,
      'data': ?data,
    });
    _connected ? _channel!.sink.add(message) : _pending.add(message);
  }

  @override
  Future<void> add(Printer printer) async => _send('add', printer: printer);

  @override
  Future<void> update(
    Printer printer, {
    required String name,
    required int port,
    required int paperMm,
  }) async => _send(
    'update',
    target: printer,
    printer: Printer(name: name, port: port, paperMm: paperMm),
  );

  @override
  Future<void> remove(Printer printer) async =>
      _send('remove', target: printer);

  @override
  void clear(Printer printer) => _send('clear', target: printer);

  @override
  void submit(Printer printer, Uint8List data) =>
      _send('submit', target: printer, data: base64Encode(data));

  void close() {
    _closed = true;
    _channel?.sink.close();
  }
}
