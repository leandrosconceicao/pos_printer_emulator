import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'escpos.dart';
import 'printer.dart';

/// Mantém as impressoras, suas portas TCP, a API HTTP e, com [token], a versão
/// web. Não depende do Flutter, para rodar também em `bin/server.dart`.
class PrinterHub extends Hub {
  PrinterHub(
    this.printers, {
    this.httpPort = 8080,
    this.idle = const Duration(seconds: 1),
    this.maxBytes = 16 * 1024 * 1024,
    this.token,
    this.webRoot,
    this.tcpAddress = '0.0.0.0',
    this.onConfigChanged,
  });

  @override
  final List<Printer> printers;
  @override
  final int httpPort;

  /// Silêncio que encerra um trabalho em conexão mantida aberta.
  final Duration idle;
  final int maxBytes;

  /// Exigido na API e na versão web. Nulo: API aberta e sem versão web.
  final String? token;

  /// Pasta com o resultado de `flutter build web`.
  final Directory? webRoot;

  /// Endereço das portas TCP das impressoras, que não têm como pedir senha.
  final String tcpAddress;

  final void Function()? onConfigChanged;

  @override
  String? error;
  HttpServer? _http;
  final Map<Printer, ServerSocket> _sockets = {};
  final Set<WebSocket> _viewers = {};
  final Map<String, File> _webFiles = {};
  final _changes = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  String howToSend(Printer printer) =>
      'Envie ESC/POS para a porta ${printer.port} deste computador.';

  Future<void> start() async {
    final root = webRoot;
    if (root != null && root.existsSync()) {
      // Só o que está nesta lista é servido, então a URL nunca vira caminho.
      for (final f in root.listSync(recursive: true).whereType<File>()) {
        final path = f.path
            .substring(root.path.length)
            .replaceAll(Platform.pathSeparator, '/');
        _webFiles[path.startsWith('/') ? path : '/$path'] = f;
      }
    }
    await Future.wait(printers.map(_open));
    try {
      _http = await HttpServer.bind(InternetAddress.anyIPv4, httpPort);
      _http!.listen(_handleHttp);
    } on SocketException catch (e) {
      error = 'API HTTP indisponível na porta $httpPort: ${_reason(e)}';
    }
    _changed();
  }

  Future<void> stop() async {
    for (final viewer in _viewers.toList()) {
      unawaited(viewer.close());
    }
    await _http?.close(force: true);
    await Future.wait(printers.map(_close));
  }

  /// Avisa a tela local e reenvia tudo às páginas web.
  void _changed() {
    _changes.add(null);
    if (_viewers.isEmpty) return;
    final state = _state();
    for (final viewer in _viewers) {
      viewer.add(state);
    }
  }

  String _state() => jsonEncode({
    'httpPort': httpPort,
    'printers': [
      for (final p in printers)
        {
          ...p.toJson(),
          'online': p.online,
          'error': p.error,
          'jobs': p.jobs.map(_jobJson).toList(),
        },
    ],
  });

  static Map<String, dynamic> _jobJson(Job job) => {
    'time': job.time.millisecondsSinceEpoch,
    'data': base64Encode(job.data),
  };

  @override
  Future<void> add(Printer printer) async {
    printers.add(printer);
    onConfigChanged?.call();
    await _open(printer);
    _changed();
  }

  @override
  Future<void> update(
    Printer printer, {
    required String name,
    required int port,
    required int paperMm,
  }) async {
    final oldPort = printer.port;
    printer
      ..name = name
      ..port = port;
    if (printer.paperMm != paperMm) {
      printer.paperMm = paperMm;
      for (final job in printer.jobs) {
        job.receipts = parseEscPos(job.data, printer.dots);
      }
    }
    onConfigChanged?.call();
    // Sem conexão, tenta de novo mesmo que a porta seja a mesma.
    if (oldPort != port || !printer.online) {
      await _close(printer);
      await _open(printer);
    }
    _changed();
  }

  @override
  Future<void> remove(Printer printer) async {
    printers.remove(printer);
    onConfigChanged?.call();
    await _close(printer);
    _changed();
  }

  @override
  void clear(Printer printer) {
    printer.jobs.clear();
    _changed();
  }

  @override
  void submit(Printer printer, Uint8List data) {
    final job = printer.addJob(data, DateTime.now());
    if (job == null) return;
    _changes.add(null);
    if (_viewers.isEmpty) return;
    final message = jsonEncode({'port': printer.port, 'job': _jobJson(job)});
    for (final viewer in _viewers) {
      viewer.add(message);
    }
  }

  static String _reason(SocketException e) => e.osError?.message ?? e.message;

  Future<void> _open(Printer printer) async {
    try {
      final socket = await ServerSocket.bind(tcpAddress, printer.port);
      _sockets[printer] = socket;
      printer
        ..online = true
        ..error = null;
      socket.listen((client) => _handleClient(printer, client));
    } on SocketException catch (e) {
      printer.error = 'Porta ${printer.port} indisponível: ${_reason(e)}';
    }
  }

  Future<void> _close(Printer printer) async {
    printer.online = false;
    await _sockets.remove(printer)?.close();
  }

  void _handleClient(Printer printer, Socket client) {
    final buffer = BytesBuilder();
    final status = StatusResponder();
    Timer? timer;

    void finish() {
      timer?.cancel();
      if (buffer.isNotEmpty) submit(printer, buffer.takeBytes());
    }

    // O cliente pode fechar sem ler as respostas de status.
    client.done.catchError((_) {});
    client.listen(
      (chunk) {
        final reply = status.scan(chunk);
        if (reply.isNotEmpty) client.add(reply);
        if (buffer.length + chunk.length > maxBytes) {
          timer?.cancel();
          buffer.clear();
          client.destroy();
          printer.error = 'Trabalho descartado: passou de $maxBytes bytes';
          _changed();
          return;
        }
        buffer.add(chunk);
        timer?.cancel();
        timer = Timer(idle, finish);
      },
      onDone: () {
        finish();
        client.destroy();
      },
      onError: (_) {
        finish();
        client.destroy();
      },
      cancelOnError: true,
    );
  }

  Future<void> _handleHttp(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    try {
      if (token != null) {
        if (path == '/ws') return await _handleViewer(request);
        final file = _webFiles[path == '/' ? '/index.html' : path];
        if (file != null && request.method == 'GET') {
          response.headers
            ..contentType = _contentType(file.path)
            ..set('cache-control', 'no-cache');
          await response.addStream(file.openRead());
          return await response.close();
        }
        // PDVs que rodam no navegador. Seguro porque o token não é um cookie.
        response.headers.set('access-control-allow-origin', '*');
        if (request.method == 'OPTIONS') {
          response
            ..statusCode = 204
            ..headers.set(
              'access-control-allow-headers',
              'authorization, content-type',
            )
            ..headers.set('access-control-allow-methods', 'POST');
          return await response.close();
        }
      }
      final (code, message) = await _print(request);
      if (code == 401) response.headers.set('www-authenticate', 'Bearer');
      response
        ..statusCode = code
        ..headers.contentType = ContentType.text
        ..write(message);
      await response.close();
    } on IOException {
      // Cliente desconectou no meio do envio.
    }
  }

  static ContentType _contentType(String path) =>
      switch (path.split('.').last) {
        'html' => ContentType.html,
        'js' || 'mjs' => ContentType('text', 'javascript', charset: 'utf-8'),
        'json' => ContentType.json,
        'wasm' => ContentType('application', 'wasm'),
        'png' => ContentType('image', 'png'),
        _ => ContentType.binary,
      };

  bool _authorized(String? candidate) {
    final expected = token;
    if (expected == null) return true;
    if (candidate == null || candidate.length != expected.length) return false;
    // Compara tudo sempre, para o tempo de resposta não revelar o token.
    var difference = 0;
    for (var i = 0; i < expected.length; i++) {
      difference |= expected.codeUnitAt(i) ^ candidate.codeUnitAt(i);
    }
    return difference == 0;
  }

  /// Página web conectada. A primeira mensagem precisa trazer o token: o
  /// navegador não envia cabeçalhos próprios ao abrir um WebSocket.
  Future<void> _handleViewer(HttpRequest request) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = 400;
      return request.response.close();
    }
    final socket = await WebSocketTransformer.upgrade(request);
    socket.pingInterval = const Duration(seconds: 20);
    final loginTimeout = Timer(
      const Duration(seconds: 10),
      () => socket.close(wsUnauthorized),
    );
    var loggedIn = false;
    socket.listen(
      (message) async {
        try {
          final json = jsonDecode(message as String) as Map<String, dynamic>;
          if (loggedIn) return await _command(json);
          loginTimeout.cancel();
          if (!_authorized(json['token'] as String?)) {
            await socket.close(wsUnauthorized);
            return;
          }
          loggedIn = true;
          socket.add(_state());
          _viewers.add(socket);
        } catch (_) {
          // Mensagem malformada: só uma página com defeito ou alterada envia.
          await socket.close(WebSocketStatus.policyViolation);
        }
      },
      onDone: () {
        loginTimeout.cancel();
        _viewers.remove(socket);
      },
      onError: (_) {},
    );
  }

  /// Ação pedida por uma página web. Se for inválida, por exemplo porque outra
  /// página acabou de remover a impressora, reenvia o estado atual.
  Future<void> _command(Map<String, dynamic> json) async {
    final action = json['action'];
    final target = printers.where((p) => p.port == json['target']).firstOrNull;
    if (action == 'add' || (action == 'update' && target != null)) {
      final edited = Printer.fromJson(json['printer'] as Map<String, dynamic>);
      if (edited.name.trim().isEmpty ||
          !const {58, 80}.contains(edited.paperMm) ||
          validatePort(edited.port, action == 'add' ? null : target) != null) {
        return _changed();
      }
      if (action == 'add') return add(edited);
      return update(
        target!,
        name: edited.name,
        port: edited.port,
        paperMm: edited.paperMm,
      );
    }
    if (target == null) return _changed();
    switch (action) {
      case 'remove':
        await remove(target);
      case 'clear':
        clear(target);
      case 'submit':
        final data = base64Decode(json['data'] as String);
        if (data.length <= maxBytes) submit(target, data);
    }
  }

  Future<(int, String)> _print(HttpRequest request) async {
    final auth = request.headers['authorization'];
    const scheme = 'Bearer ';
    final sent = auth?.length == 1 && auth!.single.startsWith(scheme)
        ? auth.single.substring(scheme.length)
        : null;
    if (!_authorized(sent)) {
      return (401, 'Envie o cabeçalho Authorization: Bearer {token}');
    }
    final path = request.uri.pathSegments;
    final port = path.length == 2 && path[0] == 'print'
        ? int.tryParse(path[1])
        : null;
    final printer = printers.where((p) => p.port == port).firstOrNull;
    if (printer == null) return (404, 'Use POST /print/{porta da impressora}');
    if (request.method != 'POST') return (405, 'Use POST');

    final type = request.headers.contentType?.mimeType;
    if (type != 'text/plain' && type != 'application/octet-stream') {
      return (415, 'Use text/plain ou application/octet-stream');
    }
    final body = BytesBuilder();
    await for (final chunk in request) {
      if (body.length + chunk.length > maxBytes) {
        return (413, 'Limite de $maxBytes bytes');
      }
      body.add(chunk);
    }
    final bytes = body.takeBytes();
    submit(
      printer,
      type == 'text/plain'
          ? encodeText(utf8.decode(bytes, allowMalformed: true))
          : bytes,
    );
    return (200, 'OK');
  }
}

/// Responde "online, com papel" a `DLE EOT n` e `GS r n`, mesmo que o comando
/// chegue dividido em dois pacotes.
class StatusResponder {
  // shortcut: não distingue comandos de bytes iguais dentro de uma imagem,
  // rastrear os tamanhos dos comandos se uma resposta a mais atrapalhar um PDV.
  int _previous = 0, _beforePrevious = 0;

  List<int> scan(List<int> chunk) {
    final reply = <int>[];
    for (final b in chunk) {
      if (_beforePrevious == 0x10 && _previous == 0x04 && b >= 1 && b <= 4) {
        reply.add(0x12);
      } else if (_beforePrevious == 0x1D &&
          _previous == 0x72 &&
          const {1, 2, 49, 50}.contains(b)) {
        reply.add(0x00);
      }
      _beforePrevious = _previous;
      _previous = b;
    }
    return reply;
  }
}
