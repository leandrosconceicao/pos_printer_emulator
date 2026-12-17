import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

/// Versão deste executável. Vazia fora do pipeline: sem verificação.
const appVersion = String.fromEnvironment('APP_VERSION');

/// Repositório no GitHub (dono/nome), informado pelo pipeline.
const appRepository = String.fromEnvironment('REPO');

class UpdateInfo {
  const UpdateInfo(this.version, this.url);
  final String version;

  /// Página da versão, com os arquivos para baixar.
  final String url;
}

/// [latest] é mais nova que [current]? Aceita "v1.2.3" e "1.2.3".
/// Versões em formato desconhecido nunca contam como mais novas.
bool isNewer(String latest, String current) {
  List<int>? parse(String v) {
    final parts = v.replaceFirst(RegExp('^v'), '').split('.');
    final numbers = parts.map(int.tryParse).toList();
    if (parts.length != 3 || numbers.contains(null)) return null;
    return numbers.cast<int>();
  }

  final a = parse(latest), b = parse(current);
  if (a == null || b == null) return false;
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

/// Consulta a última versão publicada. Nula se já é a última, se este
/// executável não veio do pipeline ou se a consulta falhou: sem conexão o
/// app continua funcionando.
Future<UpdateInfo?> checkForUpdate({
  String current = appVersion,
  String repository = appRepository,
  Uri? api,
}) async {
  if (current.isEmpty || repository.isEmpty) return null;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.getUrl(
      api ?? Uri.https('api.github.com', '/repos/$repository/releases/latest'),
    );
    request.headers
      ..set('accept', 'application/vnd.github+json')
      ..set('user-agent', 'pos-printer-emulator');
    final response = await request.close().timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      await response.drain<void>();
      return null;
    }
    final json =
        jsonDecode(await utf8.decodeStream(response)) as Map<String, dynamic>;
    final tag = json['tag_name'] as String;
    if (!isNewer(tag, current)) return null;
    return UpdateInfo(
      tag.replaceFirst(RegExp('^v'), ''),
      json['html_url'] as String,
    );
  } catch (e) {
    debugPrint('Falha ao verificar atualizações: $e');
    return null;
  } finally {
    client.close(force: true);
  }
}

/// Abre [url] no navegador padrão, sem depender de um plugin.
Future<void> openInBrowser(String url) async {
  try {
    if (Platform.isWindows) {
      await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
    } else if (Platform.isMacOS) {
      await Process.run('open', [url]);
    } else {
      await Process.run('xdg-open', [url]);
    }
  } catch (e) {
    debugPrint('Falha ao abrir o navegador: $e');
  }
}

/// Tela que substitui o app quando há versão nova.
class UpdateRequiredPage extends StatelessWidget {
  const UpdateRequiredPage(this.update, {super.key});
  final UpdateInfo update;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Atualize para a versão ${update.version}',
                  style: text.headlineSmall,
                ),
                const SizedBox(height: 12),
                Text(
                  'Esta versão ($appVersion) não pode mais ser usada, e as '
                  'impressoras pararam de receber comandas. Baixe a nova '
                  'versão, substitua os arquivos e abra o emulador de novo.',
                  style: text.bodyLarge,
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: () => openInBrowser(update.url),
                  icon: const Icon(Icons.download),
                  label: Text('Baixar versão ${update.version}'),
                ),
                const SizedBox(height: 16),
                SelectableText(
                  update.url,
                  style: text.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
