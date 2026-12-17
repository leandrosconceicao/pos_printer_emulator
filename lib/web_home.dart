import 'package:flutter/material.dart';

import 'main.dart';
import 'remote.dart';

/// Entrada da versão web: pede o token e depois mostra a mesma tela do desktop.
class WebHome extends StatefulWidget {
  const WebHome({
    super.key,
    required this.server,
    required this.savedToken,
    required this.onLogin,
    this.shown = const [],
    this.onShownChanged,
  });
  final Uri server;
  final String? savedToken;
  final void Function(String token) onLogin;
  final List<int> shown;
  final ValueChanged<List<int>>? onShownChanged;

  @override
  State<WebHome> createState() => _WebHomeState();
}

class _WebHomeState extends State<WebHome> {
  final _token = TextEditingController();
  RemoteHub? _hub;

  @override
  void initState() {
    super.initState();
    if (widget.savedToken case final token?) {
      _hub = RemoteHub(widget.server, token);
    }
  }

  @override
  void dispose() {
    _hub?.close();
    _token.dispose();
    super.dispose();
  }

  void _login() {
    final token = _token.text.trim();
    if (token.isEmpty) return;
    widget.onLogin(token);
    _hub?.close();
    setState(() => _hub = RemoteHub(widget.server, token));
  }

  @override
  Widget build(BuildContext context) {
    final hub = _hub;
    if (hub == null) return _loginPage(null);
    return StreamBuilder(
      key: ObjectKey(hub),
      stream: hub.changes,
      builder: (context, _) {
        if (hub.rejected) return _loginPage('Token recusado pelo servidor');
        if (hub.ready) {
          return HomePage(
            hub,
            shown: widget.shown,
            onShownChanged: widget.onShownChanged,
          );
        }
        return Scaffold(
          body: Center(child: Text(hub.error ?? 'Conectando ao servidor')),
        );
      },
    );
  }

  Widget _loginPage(String? error) => Scaffold(
    body: Center(
      child: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Emulador de impressora POS',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _token,
              autofocus: true,
              obscureText: true,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: 'Token de acesso',
                helperText: 'Aparece no terminal ao iniciar o servidor',
                errorText: error,
              ),
              onSubmitted: (_) => _login(),
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _login, child: const Text('Entrar')),
          ],
        ),
      ),
    ),
  );
}
